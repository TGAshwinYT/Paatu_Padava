import '../../core/dsa/bk_tree.dart';
import '../../core/dsa/indic_phonetic_key.dart';
import '../../domain/models/song.dart';
import 'search_click_feedback_service.dart';

/// Computes phonetic sound-key relevance boosts and click-feedback boosts
/// so Tanglish/Manglish spelling variants ("punjiri" vs "punchiri") rank
/// alongside exact matches.
class SoundKeyScorer {
  SoundKeyScorer._();

  static double phoneticBoost(String query, Song song) {
    final qClean = query.toLowerCase().trim();
    final tClean = song.title.toLowerCase().trim();
    if (qClean.isNotEmpty && tClean.contains(qClean)) {
      return 0.0;
    }
    final qSound = IndicPhoneticKey.toSoundKey(query);
    if (qSound.length < 3) return 0.0;

    final titleSound = IndicPhoneticKey.toSoundKey(song.title);
    if (titleSound.isEmpty) return 0.0;

    if (titleSound == qSound) return 0.35;
    if (titleSound.startsWith(qSound)) return 0.25;
    if (titleSound.contains(qSound)) return 0.18;

    final qTokens = qSound.split(' ').where((t) => t.length >= 3).toList();
    if (qTokens.isEmpty) return 0.0;
    final titleTokens = titleSound.split(' ').where((t) => t.length >= 3).toList();

    int matched = 0;
    for (final qTok in qTokens) {
      if (titleTokens.any((t) => t == qTok || IndicPhoneticKey.isNearSoundMatch(qTok, t))) {
        matched++;
      }
    }
    if (matched == 0) return 0.0;
    return 0.22 * (matched / qTokens.length);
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
          favorites.any((f) => f.artist.toLowerCase().contains(primaryArtist))) {
        boost += 0.08;
      }
    }

    if (history != null && history.isNotEmpty && primaryArtist.length >= 3) {
      int artistPlays = 0;
      for (final h in history.take(60)) {
        if (h.artist.toLowerCase().contains(primaryArtist)) {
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
    final affinity = personalAffinityBoost(song, history: history, favorites: favorites);
    return (baseScore + clickBoost + soundBoost + affinity).clamp(0.0, 1.0);
  }

  static bool titleMatchesOrPhonetic(String title, String queryLower) {
    final t = title.toLowerCase().trim();
    if (t == queryLower || t.contains(queryLower) || queryLower.contains(t)) return true;
    if (t.length >= 3 && queryLower.length >= 3 && (t.length - queryLower.length).abs() <= 2) {
      if (BkTree.levenshteinDistance(t, queryLower, maxDistance: 2) <= 2) return true;
    }
    final qSound = IndicPhoneticKey.toSoundKey(queryLower);
    if (qSound.length < 3) return false;
    final tSound = IndicPhoneticKey.toSoundKey(t);
    return tSound == qSound ||
        tSound.startsWith(qSound) ||
        IndicPhoneticKey.isNearSoundMatch(tSound, qSound);
  }
}
