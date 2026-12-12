import 'dart:async';
import '../../core/dsa/indic_phonetic_key.dart';
import '../../domain/models/song.dart';
import '../network/saavn_client.dart';
import '../platform/app_logger.dart';
import '../storage/catalog_sound_index.dart';
import 'phonetic_variant_generator.dart';
import 'search_click_feedback_service.dart';

/// Executes parallel phonetic JioSaavn queries when a query has Indic spelling
/// ambiguity, while short-circuiting to 1-2 targeted requests when click memory
/// or local sound-key catalog already knows the canonical title.
class PhoneticRemoteDispatcher {
  PhoneticRemoteDispatcher._();

  static Future<List<Song>> searchSaavnParallel(
    String query, {
    String? language,
    int limit = 25,
    int page = 1,
    bool allowPhoneticExpansion = true,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final clean = query.trim();
    if (clean.isEmpty) return const [];

    final queries = <String>[clean];
    final seenLower = <String>{clean.toLowerCase()};

    if (allowPhoneticExpansion) {
      // Fast-path 1: learned click-rewrite title (e.g. "punjiri" -> "Punchiri").
      final learnedTitle = SearchClickFeedbackService.getLearnedTitle(clean);
      if (learnedTitle != null && seenLower.add(learnedTitle.toLowerCase())) {
        queries.add(learnedTitle);
      }

      // Fast-path 2: local CatalogSoundIndex already knows a matching title.
      if (queries.length == 1) {
        final localHits = CatalogSoundIndex.search(clean, limit: 1, language: language);
        if (localHits.isNotEmpty) {
          final qSound = IndicPhoneticKey.toSoundKey(clean);
          final hitTitle = localHits.first.title.trim();
          final hitSound = IndicPhoneticKey.toSoundKey(hitTitle);
          if (hitSound == qSound && seenLower.add(hitTitle.toLowerCase())) {
            queries.add(hitTitle);
          }
        }
      }

      // Parallel phonetic expansion only when no fast-path hit was found (and page 1).
      if (queries.length == 1 && page == 1) {
        for (final variant in PhoneticVariantGenerator.generate(clean, maxVariants: 2)) {
          if (seenLower.add(variant.toLowerCase())) {
            queries.add(variant);
          }
        }
      }
    }

    int successCount = 0;
    Object? lastError;

    final results = await Future.wait(
      queries.map((q) async {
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
      }),
    );

    if (successCount == 0 && lastError != null) {
      throw lastError!;
    }

    final merged = <Song>[];
    final seenIds = <String>{};
    for (final batch in results) {
      for (final song in batch) {
        if (song.id.isNotEmpty && seenIds.add(song.id)) {
          merged.add(song);
        }
      }
    }

    if (merged.isNotEmpty) {
      CatalogSoundIndex.indexSongs(merged);
    }
    return merged;
  }
}
