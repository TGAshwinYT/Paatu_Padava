import '../../domain/models/song.dart';
import '../../services/audio/queue_cooldown_manager.dart';
import '../../services/network/api_client.dart';
import '../../services/platform/app_logger.dart';
import '../../services/storage/blacklist_manager.dart';
import '../../services/storage/settings_manager.dart';
import '../language_detector.dart';
import '../next_track_strategy.dart';

/// Shared helper for Autoplay and Smart Shuffle that fetches backend ML
/// recommendations asynchronously, applies full client filter parity, and
/// forwards deduplicated tracks only while [isStillValid] remains true.
class BackendRecommendationEnricher {
  BackendRecommendationEnricher._();

  static Future<List<Song>> enrich({
    required Song seedSong,
    required List<Song> existingSongs,
    required bool Function() isStillValid,
    required void Function(List<Song> enriched) onEnriched,
    int limit = 10,
    Future<List<Song>> Function(Song seed, String targetLang, int limit)? fetchOverride,
  }) async {
    try {
      final targetLang = LanguageDetector.inferSongLanguage(seedSong);
      final raw = await (fetchOverride != null
          ? fetchOverride(seedSong, targetLang, limit)
          : ApiClient.fetchRecommendations(
              seedSong.id,
              artist: seedSong.primaryArtist,
              language: targetLang,
              limit: limit,
            ));
      if (raw.isEmpty || !isStillValid()) return const [];

      final existingKeys = existingSongs.map((s) => s.canonicalBaseKey).toSet();
      final filtered = <Song>[];
      for (final candidate in raw) {
        if (candidate.title.trim().isEmpty) continue;
        if (candidate.isSameSongOrDub(seedSong)) continue;
        if (existingSongs.any((e) => e.isSameSongOrDub(candidate)) ||
            existingKeys.contains(candidate.canonicalBaseKey)) {
          continue;
        }
        if (BlacklistManager.isBlacklisted(candidate)) continue;
        if (QueueCooldownManager.isCoolingDown(candidate)) continue;
        if (SettingsManager.sameLanguageLock &&
            !LanguageDetector.isLanguageCompatible(candidate, targetLang)) {
          continue;
        }
        existingKeys.add(candidate.canonicalBaseKey);
        filtered.add(candidate.copyWith(isSmartRecommended: true));
      }
      if (filtered.isEmpty || !isStillValid()) return const [];

      final dispersed = enforceArtistDispersionAndNoBackToBack(
        filtered,
        seedArtist: seedSong.primaryArtist,
        count: limit,
      );
      if (dispersed.isEmpty || !isStillValid()) return const [];

      onEnriched(dispersed);
      return dispersed;
    } catch (e) {
      AppLogger.debug('BackendRecommendationEnricher', 'Backend ML enrichment notice: $e');
      return const [];
    }
  }
}
