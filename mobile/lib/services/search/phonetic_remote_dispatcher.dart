import 'dart:async';
import '../../core/dsa/indic_phonetic_key.dart';
import '../../domain/models/song.dart';
import '../network/saavn_client.dart';
import '../platform/app_logger.dart';
import '../storage/catalog_sound_index.dart';
import '../youtube_client.dart';
import 'phonetic_variant_generator.dart';
import 'search_click_feedback_service.dart';

/// Executes 1 primary JioSaavn request first to avoid rate limits and latency,
/// falling back to YouTube Suggest (crowd-sourced spelling oracle), phonetic
/// variants, and 4-5 char prefix queries only when primary results are weak.
class PhoneticRemoteDispatcher {
  PhoneticRemoteDispatcher._();

  static final Map<String, String> _lastSuggestedRewrite = <String, String>{};

  /// Returns the crowd-sourced or phonetic rewrite discovered for [query],
  /// so YouTube fallback searches can also use the corrected spelling.
  static String? getSuggestedRewrite(String query) =>
      _lastSuggestedRewrite[query.trim().toLowerCase()];

  static bool _hasStrongMatch(String query, List<Song> songs) {
    if (songs.isEmpty) return false;
    final qLower = query.toLowerCase().trim();
    final qCore = qLower
        .replaceAll(RegExp(r'\b(songs?|hits?|ost|album|jukebox|tamil|telugu|hindi|malayalam|kannada)\b'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final effectiveQ = qCore.isNotEmpty ? qCore : qLower;
    final qStrict = IndicPhoneticKey.toStrictSoundKey(effectiveQ);
    for (final s in songs.take(5)) {
      final tLower = s.title.toLowerCase().trim();
      final aLower = s.artist.toLowerCase().trim();
      final albLower = s.album.toLowerCase().trim();
      if (tLower.contains(effectiveQ) ||
          aLower.contains(effectiveQ) ||
          albLower.contains(effectiveQ)) {
        return true;
      }
      if (qStrict.length >= 3) {
        final tStrict = IndicPhoneticKey.toStrictSoundKey(tLower);
        final aStrict = IndicPhoneticKey.toStrictSoundKey(aLower);
        if (tStrict == qStrict ||
            tStrict.startsWith(qStrict) ||
            aStrict.contains(qStrict)) {
          return true;
        }
      }
    }
    return false;
  }

  static Future<List<Song>> searchSaavnParallel(
    String query, {
    String? language,
    int limit = 25,
    int page = 1,
    bool allowPhoneticExpansion = true,
    void Function(List<Song> primary)? onPrimaryReady,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final clean = query.trim();
    if (clean.isEmpty) return const [];

    final initialQueries = <String>[clean];
    final seenLower = <String>{clean.toLowerCase()};

    if (allowPhoneticExpansion) {
      final learnedTitle = SearchClickFeedbackService.getLearnedTitle(clean);
      if (learnedTitle != null && seenLower.add(learnedTitle.toLowerCase())) {
        initialQueries.add(learnedTitle);
        _lastSuggestedRewrite[clean.toLowerCase()] = learnedTitle;
      } else {
        final localHits = CatalogSoundIndex.search(clean, limit: 1, language: language);
        if (localHits.isNotEmpty) {
          final qStrict = IndicPhoneticKey.toStrictSoundKey(clean);
          final hitTitle = localHits.first.title.trim();
          if (IndicPhoneticKey.toStrictSoundKey(hitTitle) == qStrict &&
              seenLower.add(hitTitle.toLowerCase())) {
            initialQueries.add(hitTitle);
            _lastSuggestedRewrite[clean.toLowerCase()] = hitTitle;
          }
        }
      }
    }

    int successCount = 0;
    Object? lastError;

    Future<List<Song>> fetchOne(String q) async {
      try {
        final res = await SaavnClient.search(
          q,
          limit: limit,
          page: page,
          language: language,
        ).timeout(timeout);
        successCount++;
        return res;
      } catch (e) {
        lastError = e;
        AppLogger.debug('PhoneticRemoteDispatcher', 'Saavn query "$q" failed: $e');
        return <Song>[];
      }
    }

    final primaryBatches = await Future.wait(initialQueries.map(fetchOne));
    final merged = <Song>[];
    final seenIds = <String>{};
    for (final batch in primaryBatches) {
      for (final song in batch) {
        if (song.id.isNotEmpty && seenIds.add(song.id)) {
          merged.add(song);
        }
      }
    }

    // Weak-only fallback: emit primary results immediately, then fetch fallback.
    if (allowPhoneticExpansion && page == 1 && (merged.length < 3 || !_hasStrongMatch(clean, merged))) {
      if (merged.isNotEmpty) {
        onPrimaryReady?.call(List<Song>.from(merged));
      }
      final fallbackQueries = <String>[];
      String? ytSuggestion;
      try {
        final suggestions = await YouTubeClient.getSearchSuggestions(clean)
            .timeout(const Duration(milliseconds: 600), onTimeout: () => <String>[]);
        for (final s in suggestions) {
          final cand = s.trim();
          if (cand.isNotEmpty && seenLower.add(cand.toLowerCase())) {
            ytSuggestion = cand;
            fallbackQueries.add(cand);
            break;
          }
        }
      } catch (e) {
        AppLogger.debug('PhoneticRemoteDispatcher', 'YouTube suggest fallback notice: $e');
      }

      for (final v in PhoneticVariantGenerator.generate(clean, maxVariants: 1)) {
        if (seenLower.add(v.toLowerCase())) {
          fallbackQueries.add(v);
        }
      }
      if (ytSuggestion == null && clean.length >= 6) {
        final prefix = clean.substring(0, 5).trim();
        if (prefix.length >= 4 && seenLower.add(prefix.toLowerCase())) {
          fallbackQueries.add(prefix);
        }
      }

      if (fallbackQueries.isNotEmpty) {
        _lastSuggestedRewrite[clean.toLowerCase()] = ytSuggestion ?? fallbackQueries.first;
        final fallbackBatches = await Future.wait(fallbackQueries.map(fetchOne));
        for (final batch in fallbackBatches) {
          for (final song in batch) {
            if (song.id.isNotEmpty && seenIds.add(song.id)) {
              merged.add(song);
            }
          }
        }
      }
    }

    if (successCount == 0 && lastError != null) {
      throw lastError!;
    }
    if (merged.isNotEmpty) {
      CatalogSoundIndex.indexSongs(merged);
    }
    return merged;
  }
}
