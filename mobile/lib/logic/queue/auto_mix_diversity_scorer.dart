import '../../domain/models/song.dart';
import '../../services/storage/download_manager.dart';
import '../../services/storage/favorites_manager.dart';
import '../../services/storage/history_manager.dart';
import '../../services/storage/settings_manager.dart';

/// Applies cross-session anti-repeat, familiarity balancing, and soft
/// preferred-language scoring to Auto-Mix candidates.
class AutoMixDiversityScorer {
  AutoMixDiversityScorer._();

  static ({
    Set<String> preferredLanguages,
    Set<String> recentHistoryIds,
    Set<String> familiarIds,
  }) snapshotContext() {
    final preferredLanguages = SettingsManager.preferredLanguages
        .map((l) => l.trim().toLowerCase())
        .where((l) => l.isNotEmpty)
        .toSet();
    final recentHistoryIds = HistoryManager.getHistory()
        .take(100)
        .map((s) => s.id)
        .toSet();
    final familiarIds = <String>{
      ...FavoritesManager.getFavorites().map((s) => s.id),
      ...DownloadManager.getDownloadedSongs().map((s) => s.id),
    };
    return (
      preferredLanguages: preferredLanguages,
      recentHistoryIds: recentHistoryIds,
      familiarIds: familiarIds,
    );
  }

  static double adjustScore(
    Song candidate, {
    required Set<String> preferredLanguages,
    required Set<String> recentHistoryIds,
    required Set<String> familiarIds,
  }) {
    double delta = 0.0;
    if (recentHistoryIds.contains(candidate.id)) {
      delta -= 0.55;
    }
    if (familiarIds.contains(candidate.id)) {
      delta -= 0.25;
    }
    final lang = (candidate.language ?? '').trim().toLowerCase();
    if (preferredLanguages.isNotEmpty &&
        lang.isNotEmpty &&
        lang != 'unknown' &&
        !preferredLanguages.contains(lang)) {
      delta -= 0.75;
    }
    return delta;
  }
}
