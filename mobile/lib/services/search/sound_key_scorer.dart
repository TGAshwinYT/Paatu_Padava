import 'dart:math' as math;
import '../../core/dsa/bk_tree.dart';
import '../../core/dsa/indic_phonetic_key.dart';
import '../../domain/models/song.dart';
import 'search_click_feedback_service.dart';

/// Computes strict phonetic sound-key boosts (without over-merging pairs like
/// kadal/kathal or mari/maari), popularity weighting, and personal affinity
/// boosts, with a bounded per-session key cache for fast sorting.
class SoundKeyScorer {
  SoundKeyScorer._();

  static const int _maxCachedKeys = 256;
  static final Map<String, String> _strictKeyCache = <String, String>{};

  static String _cachedStrictKey(String text) {
    final existing = _strictKeyCache[text];
    if (existing != null) return existing;
    final key = IndicPhoneticKey.toStrictSoundKey(text);
    if (_strictKeyCache.length >= _maxCachedKeys) {
      _strictKeyCache.remove(_strictKeyCache.keys.first);
    }
    _strictKeyCache[text] = key;
    return key;
  }

  static double phoneticBoost(String query, Song song) {
    final qClean = query.toLowerCase().trim();
    final tClean = song.title.toLowerCase().trim();
    if (qClean.isNotEmpty && tClean.contains(qClean)) {
      return 0.0;
    }
    final qStrict = _cachedStrictKey(query);
    if (qStrict.length < 3) return 0.0;

    final titleStrict = _cachedStrictKey(song.title);
    if (titleStrict.isEmpty) return 0.0;

    double matchScore = 0.0;
    if (titleStrict == qStrict) {
      matchScore = 0.35;
    } else if (titleStrict.startsWith(qStrict)) {
      matchScore = 0.25;
    } else if (titleStrict.contains(qStrict)) {
      matchScore = 0.18;
    } else {
      final qTokens = qStrict.split(' ').where((t) => t.length >= 3).toList();
      if (qTokens.isEmpty) return 0.0;
      final titleTokens = titleStrict.split(' ').where((t) => t.length >= 3).toList();
      int matched = 0;
      for (final qTok in qTokens) {
        if (titleTokens.any((t) =>
            t == qTok ||
            (qTok.length >= 6 && t.length >= 6 && IndicPhoneticKey.isNearSoundMatch(qTok, t)))) {
          matched++;
        }
      }
      if (matched > 0) {
        matchScore = 0.22 * (matched / qTokens.length);
      }
    }

    if (matchScore <= 0.0) return 0.0;
    // Popularity-weighted phonetic boost: official high-play tracks outrank
    // low-view literal typo uploads while keeping exact matches ahead.
    final popWeight = _popularityFactor(song);
    return (matchScore * (0.75 + 0.25 * popWeight)).clamp(0.0, 0.38);
  }

  static double _popularityFactor(Song song) {
    final plays = song.playCount ?? 0;
    if (plays > 0) {
      return (math.log(plays + 1) / (math.ln10 * 7.0)).clamp(0.0, 1.0);
    }
    return song.source.toLowerCase() == 'saavn' ? 0.6 : 0.3;
  }

  static double personalAffinityBoost(
    Song song, {
    List<Song>? history,
    List<Song>? favorites,
  }) {
    final artistLower = song.artist.toLowerCase().trim();
    final primaryArtist = artistLower.split(RegExp(r'[,&/]')).first.trim();
    double boost = 0.0;

    if (favorites != null && favorites.isNotEmpty) {
      if (favorites.any((f) => f.id == song.id)) {
        boost += 0.10;
      } else if (primaryArtist.length >= 3 &&
          favorites.any((f) => f.artist.toLowerCase().split(RegExp(r'[,&/]')).first.trim() == primaryArtist)) {
        boost += 0.08;
      }
    }

    if (history != null && history.isNotEmpty && primaryArtist.length >= 3) {
      int artistPlays = 0;
      for (final h in history.take(60)) {
        if (h.artist.toLowerCase().split(RegExp(r'[,&/]')).first.trim() == primaryArtist) {
          artistPlays++;
          if (artistPlays >= 3) break;
        }
      }
      if (artistPlays > 0) {
        boost += (0.04 * artistPlays).clamp(0.0, 0.10);
      }
    }
    return boost.clamp(0.0, 0.18);
  }

  static double combineScore(
    double baseScore,
    String query,
    Song song, {
    List<Song>? history,
    List<Song>? favorites,
  }) {
    final clickBoost = SearchClickFeedbackService.getClickBoost(query, song.id);
    final soundBoost = phoneticBoost(query, song);
    // Gate extra affinity boost to phonetic rescues so SearchResultRanker's
    // own gated userAffinity controls irrelevant literal misses.
    final affinity = soundBoost > 0.0
        ? personalAffinityBoost(song, history: history, favorites: favorites)
        : 0.0;
    return (baseScore + clickBoost + soundBoost + affinity).clamp(0.0, 1.0);
  }

  static bool titleMatchesOrPhonetic(String title, String queryLower) {
    if (queryLower.isEmpty) return false;
    final t = title.toLowerCase().trim();
    if (t == queryLower || t.contains(queryLower) || (t.length >= 4 && queryLower.contains(t))) return true;
    if (t.length >= 3 && queryLower.length >= 3 && (t.length - queryLower.length).abs() <= 2) {
      if (BkTree.levenshteinDistance(t, queryLower, maxDistance: 2) <= 2) return true;
    }
    final qStrict = _cachedStrictKey(queryLower);
    if (qStrict.length < 3) return false;
    final tStrict = _cachedStrictKey(t);
    return tStrict == qStrict ||
        tStrict.startsWith(qStrict) ||
        (qStrict.length >= 6 &&
            tStrict.length >= 6 &&
            IndicPhoneticKey.isNearSoundMatch(tStrict, qStrict));
  }
}
