import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart';
import '../domain/models/song.dart';
import '../services/network/api_client.dart';
import '../services/storage/history_manager.dart';
import '../services/network/saavn_client.dart';
import '../services/storage/settings_manager.dart';
import '../services/youtube_client.dart';
import '../services/audio/queue_cooldown_manager.dart';
import '../services/audio/radio_engine.dart';
import '../services/storage/catalog_database.dart';
import '../services/audio/sleep_timer_service.dart';
import 'audio_queue_handler.dart';
import 'next_track_strategy.dart';
import 'queue/backend_recommendation_enricher.dart';

enum SmartShuffleMode {
  off,        // Sequential playback
  standard,   // Intelligent nearest-neighbor reordering of user queue
  smart,      // User queue + persistent AI recommendation interleaving
}

/// Spotify-grade Smart Shuffle & Intelligent Queue Reordering Controller.
/// Features:
/// 1. Persistent anti-repetition memory (backed by HistoryManager Hive store across sessions).
/// 2. Multi-tier recommendation sourcing (Backend ML Recommender + Contextual Related + Artist hits).
/// 3. Soft language matching with scoring weights instead of shallow hard exclusions.
/// 4. Nearest-neighbor queue reordering via /api/music/shuffle-order & Markov transition chains.
class SmartShuffleController {
  final AudioQueueHandler? queueHandler;
  final ValueNotifier<SmartShuffleMode> modeNotifier = ValueNotifier(SmartShuffleMode.off);

  SmartShuffleMode get mode => modeNotifier.value;
  bool get isSmartActive => mode == SmartShuffleMode.smart;
  bool get isStandardActive => mode == SmartShuffleMode.standard;

  bool _isIngesting = false;
  bool _isProgressScheduled = false;
  final List<Song> _pendingBackendMlTracks = <Song>[];
  final LinkedHashSet<String> _sessionPlayedIds = LinkedHashSet<String>();
  final LinkedHashSet<String> _sessionPlayedKeys = LinkedHashSet<String>();
  final Map<String, int> _negativeFeedback = {};
  final Map<String, int> _positiveFeedback = {};

  SmartShuffleController({this.queueHandler}) {
    // Listen to queue changes & index updates to trigger Smart recommendation ingestion
    queueHandler?.currentIndexNotifier.addListener(_onQueueProgress);
    queueHandler?.queueNotifier.addListener(_onQueueProgress);
    SleepTimerService.instance.isActiveNotifier.addListener(_onSleepTimerStateChanged);
  }

  void _onSleepTimerStateChanged() {
    if (!SleepTimerService.instance.isActive &&
        isSmartActive &&
        (queueHandler?.player.playing ?? false)) {
      _onQueueProgress();
    }
  }

  /// O(1) LRU insertion and maintenance of recently played session tracks
  void recordRecentlyPlayed(Song song) {
    _sessionPlayedIds.remove(song.id);
    _sessionPlayedIds.add(song.id);
    _sessionPlayedKeys.remove(song.canonicalBaseKey);
    _sessionPlayedKeys.add(song.canonicalBaseKey);
    while (_sessionPlayedIds.length > 50) {
      _sessionPlayedIds.remove(_sessionPlayedIds.first);
    }
    while (_sessionPlayedKeys.length > 50) {
      _sessionPlayedKeys.remove(_sessionPlayedKeys.first);
    }
  }

  void recordFeedback({required Song song, required bool isPositive}) {
    final key = song.canonicalBaseKey;
    final artistKey = song.primaryArtist;
    if (isPositive) {
      _positiveFeedback[key] = (_positiveFeedback[key] ?? 0) + 1;
      _positiveFeedback[artistKey] = (_positiveFeedback[artistKey] ?? 0) + 1;
    } else {
      _negativeFeedback[key] = (_negativeFeedback[key] ?? 0) + 1;
      _negativeFeedback[artistKey] = (_negativeFeedback[artistKey] ?? 0) + 1;
    }
  }

  /// Records listen/skip feedback: skip (< 30s) is negative; completed listen (>= 30s) is positive
  void recordPlaybackFeedback(Song song, {required int listenedSeconds, required int totalSeconds}) {
    final isPositive = listenedSeconds >= 30;
    recordFeedback(song: song, isPositive: isPositive);
  }

  /// Calculates user affinity score for a song based on positive and negative feedback
  double getSongAffinityScore(Song song) {
    final key = song.canonicalBaseKey;
    final pos = _positiveFeedback[key] ?? 0;
    final neg = _negativeFeedback[key] ?? 0;
    return (pos - neg).toDouble();
  }

  /// Helper to check artist diversity in sliding window of size 5 (at most 1 per 5 tracks)
  bool isArtistAllowed(Song candidate, List<Song> existing) {
    final candArtist = candidate.primaryArtist;
    final window = existing.length >= 4 ? existing.sublist(existing.length - 4) : existing;
    return !window.any((s) => s.primaryArtist == candArtist);
  }

  /// Comprehensive anti-repeat exclusion set combining canonical keys across:
  /// - Current playing and upcoming queue tracks
  /// - Current session play history
  /// - Persistent Hive history across app restarts (up to 100 items)
  Set<String> _getExclusionKeys() {
    final exclusions = <String>{};
    if (queueHandler != null) {
      for (final s in queueHandler!.queue) {
        exclusions.add(s.id);
        exclusions.add(s.canonicalBaseKey);
        exclusions.add(s.canonicalSongKey);
        if (s.cleanTitleKey.isNotEmpty) exclusions.add(s.cleanTitleKey);
      }
    }
    exclusions.addAll(_sessionPlayedIds);
    exclusions.addAll(_sessionPlayedKeys);
    for (final s in HistoryManager.getHistory()) {
      exclusions.add(s.id);
      exclusions.add(s.canonicalBaseKey);
      exclusions.add(s.canonicalSongKey);
      if (s.cleanTitleKey.isNotEmpty) exclusions.add(s.cleanTitleKey);
    }
    return exclusions;
  }

  /// Microtask-debounced queue progress listener avoids redundant triggers
  /// when currentIndexNotifier and queueNotifier fire within the same frame
  void _onQueueProgress() {
    if (queueHandler == null || _isIngesting || _isProgressScheduled) return;
    if (SleepTimerService.instance.isActive) return;
    _isProgressScheduled = true;
    scheduleMicrotask(() {
      _isProgressScheduled = false;
      if (queueHandler == null || _isIngesting || SleepTimerService.instance.isActive) return;
      if (isSmartActive && queueHandler!.upcomingCount < 3) {
        ingestSmartRecommendations();
      }
    });
  }

  /// Cycles mode: Off -> Standard -> Smart -> Off
  void cycleMode() {
    switch (mode) {
      case SmartShuffleMode.off:
        setMode(SmartShuffleMode.standard);
        break;
      case SmartShuffleMode.standard:
        setMode(SmartShuffleMode.smart);
        break;
      case SmartShuffleMode.smart:
        setMode(SmartShuffleMode.off);
        break;
    }
  }

  /// Explicitly set the shuffle mode
  Future<void> setMode(SmartShuffleMode newMode) async {
    if (modeNotifier.value == newMode) return;
    modeNotifier.value = newMode;

    if (queueHandler == null) return;
    final currentIndex = queueHandler!.currentIndex;
    if (currentIndex < 0 || currentIndex >= queueHandler!.queue.length) return;
    final currentSong = queueHandler!.currentSong;

    if (newMode == SmartShuffleMode.standard) {
      // 1. Standard Shuffle: Intelligent nearest-neighbor reordering of user songs
      final upcoming = queueHandler!.queue
          .sublist(currentIndex + 1)
          .where((s) => !s.isSmartRecommended)
          .toList();

      if (upcoming.isNotEmpty) {
        final orderedIds = ApiClient.onDeviceSmartShuffle(upcoming, currentSong);
        final orderedUpcoming = _reorderQueueByIds(upcoming, orderedIds);
        queueHandler!.replaceUpcomingQueue(orderedUpcoming);
      }
    } else if (newMode == SmartShuffleMode.smart) {
      // 2. Smart Shuffle: Immediately check and interleave recommendations
      if (queueHandler!.upcomingCount < 3) {
        await ingestSmartRecommendations();
      }
    } else {
      // 3. Off: Restore sequential order and purge smart injected songs
      final originalList = queueHandler!.originalQueue;
      final originalIdx = originalList.indexWhere((s) => s.id == currentSong?.id);

      List<Song> restoredUpcoming;
      if (originalIdx != -1 && originalIdx + 1 < originalList.length) {
        restoredUpcoming = originalList.sublist(originalIdx + 1);
      } else {
        restoredUpcoming = queueHandler!.queue
            .sublist(currentIndex + 1)
            .where((s) => !s.isSmartRecommended)
            .toList();
      }
      queueHandler!.replaceUpcomingQueue(restoredUpcoming);
    }
  }

  /// Multi-tier Smart Ingestion Engine:
  /// Concurrently fetches recommendations across multiple sources (backend ML, related songs,
  /// artist hits, regional trending), deduplicates at the canonical-song level, applies
  /// artist diversity caps (at most 1 per 5 tracks), and interleaves suggestions.
  Future<void> ingestSmartRecommendations() async {
    if (queueHandler == null || _isIngesting || !isSmartActive || SleepTimerService.instance.isActive) return;
    if (queueHandler!.upcomingCount >= 4) return;

    final currentSong = queueHandler!.currentSong;
    if (currentSong == null) return;

    _isIngesting = true;
    // 1. Resolve authentic user seed without cascading: suggestions do not seed suggestions!
    Song userSeed = currentSong;
    final currentIndex = queueHandler!.currentIndex;
    for (int i = currentIndex; i >= 0; i--) {
      final s = queueHandler!.queue[i];
      if (!s.isSmartRecommended) {
        userSeed = s;
        break;
      }
    }

    final prefLangs = SettingsManager.preferredLanguages;
    final primaryLang = (userSeed.language != null && userSeed.language!.isNotEmpty)
        ? userSeed.language!.toLowerCase()
        : (prefLangs.firstOrNull ?? 'tamil').toLowerCase();

    try {
      // 2. Multi-Source Recommendation Retrieval strictly following user's Settings strategy
      final strategy = NextTrackStrategyFactory.getStrategy(SettingsManager.nextTrackStrategy);
      final bufferedMl = _pendingBackendMlTracks.isNotEmpty
          ? List<Song>.from(_pendingBackendMlTracks)
          : const <Song>[];
      _pendingBackendMlTracks.clear();

      unawaited(
        BackendRecommendationEnricher.enrich(
          seedSong: userSeed,
          existingSongs: [...queueHandler!.queue, ...bufferedMl],
          isStillValid: () =>
              isSmartActive &&
              queueHandler != null &&
              queueHandler!.currentSong?.id == currentSong.id,
          onEnriched: (enriched) {
            for (final s in enriched) {
              if (_pendingBackendMlTracks.length >= 10) break;
              if (!_pendingBackendMlTracks.any((p) => p.isSameSongOrDub(s))) {
                _pendingBackendMlTracks.add(s);
              }
            }
          },
        ),
      );

      List<Song> allCandidates = await strategy.getUpcomingTracks(
        seedSong: userSeed,
        queue: queueHandler!.queue,
        history: HistoryManager.getHistory(),
        count: 16,
      );
      if (bufferedMl.isNotEmpty) {
        allCandidates = [...bufferedMl, ...allCandidates];
      }

      // Safe local fallback if strategy candidate pool runs low
      if (allCandidates.isEmpty) {
        final List<Future<List<Song>>> fallbackFutures = [
          YouTubeClient.getRadioTracks(userSeed, limit: 12),
          SaavnClient.getRelatedSongs(userSeed.id, language: primaryLang),
          SaavnClient.search('${userSeed.artist} hits', limit: 8, language: primaryLang),
          CatalogDatabase.getSongsByArtist(userSeed.primaryArtist),
        ];
        final results = await Future.wait(fallbackFutures);
        allCandidates = results.expand((x) => x).toList();
      }

      // 3. Canonical-Level Deduplication & Feedback Scoring
      final exclusionKeys = _getExclusionKeys();
      final Set<String> seenKeys = <String>{};
      final List<MapEntry<double, Song>> scored = [];

      for (final c in allCandidates) {
        if (c.title.trim().isEmpty) continue;
        final baseKey = c.canonicalBaseKey;
        final songKey = c.canonicalSongKey;

        final titleKey = c.cleanTitleKey;

        if (exclusionKeys.contains(c.id) ||
            exclusionKeys.contains(baseKey) ||
            exclusionKeys.contains(songKey) ||
            (titleKey.isNotEmpty && exclusionKeys.contains(titleKey)) ||
            seenKeys.contains(baseKey) ||
            QueueCooldownManager.isCoolingDown(c)) {
          continue;
        }

        // Multi-Language Parity: Match seed language or any user preferred language
        final prefLangsSet = SettingsManager.preferredLanguages
            .map((l) => l.toLowerCase().trim())
            .where((l) => l.isNotEmpty)
            .toSet();
        if (c.language != null && c.language!.isNotEmpty) {
          final cLang = c.language!.toLowerCase().trim();
          if (cLang != primaryLang && prefLangsSet.isNotEmpty && !prefLangsSet.contains(cLang)) {
            continue;
          }
        }

        // Strict Anti-Cross-Language Dub Check:
        if (c.isSameSongOrDub(userSeed) ||
            (queueHandler?.queue.any((q) => c.isSameSongOrDub(q)) ?? false)) {
          continue;
        }

        seenKeys.add(baseKey);

        double score = 10.0;

        // Music Director / Composer & Artist affinity bonus
        if (RadioEngine.isSharedMusicDirectorOrComposer(userSeed, c)) {
          score += 4.5;
        } else if (c.primaryArtist == userSeed.primaryArtist) {
          score += 4.0;
        }

        // Language affinity boost (prefer exact seed language, but allow all preferred)
        if (c.language != null && c.language!.toLowerCase().trim() == primaryLang) {
          score += 2.0;
        }

        // Feedback weighting (penalize early skips, boost full listens/likes)
        final neg = _negativeFeedback[baseKey] ?? _negativeFeedback[c.primaryArtist] ?? 0;
        final pos = _positiveFeedback[baseKey] ?? _positiveFeedback[c.primaryArtist] ?? 0;
        score -= (neg * 8.0);
        score += (pos * 5.0);

        // Duration sanity bonus (2 - 7 minutes)
        if (c.duration >= 120 && c.duration <= 420) {
          score += 1.0;
        }

        scored.add(MapEntry(score, c));
      }

      scored.sort((a, b) => b.key.compareTo(a.key));
      final candidates = scored.map((e) => e.value).toList();

      if (candidates.isEmpty) {
        _isIngesting = false;
        return;
      }

      // 4. Interleave recommendations with Artist Diversity Caps without disrupting User Queue Stack
      final currentUpcoming = queueHandler!.queue.sublist(queueHandler!.currentIndex + 1).toList();
      final userQueueTracks = currentUpcoming.where((s) => s.isUserEnqueued).toList();
      final autoUpcoming = currentUpcoming.where((s) => !s.isUserEnqueued).toList();

      final List<Song> interleaved = [];
      int recoIdx = 0;

      for (int i = 0; i < autoUpcoming.length; i++) {
        interleaved.add(autoUpcoming[i]);
        if ((i + 1) % 2 == 0 && recoIdx < candidates.length) {
          // Find next candidate that clears artist cap
          int lookahead = recoIdx;
          while (lookahead < candidates.length && !isArtistAllowed(candidates[lookahead], interleaved)) {
            lookahead++;
          }
          if (lookahead < candidates.length) {
            final picked = candidates.removeAt(lookahead);
            interleaved.add(picked.copyWith(
              isSmartRecommended: true,
              language: (picked.language != null && picked.language!.isNotEmpty)
                  ? picked.language
                  : primaryLang,
            ));
          }
        }
      }

      // If upcoming queue was small, append up to 3 recommended tracks respecting diversity
      while (interleaved.length < 4 && candidates.isNotEmpty) {
        int lookahead = 0;
        while (lookahead < candidates.length && !isArtistAllowed(candidates[lookahead], interleaved)) {
          lookahead++;
        }
        if (lookahead < candidates.length) {
          final picked = candidates.removeAt(lookahead);
          interleaved.add(picked.copyWith(
            isSmartRecommended: true,
            language: (picked.language != null && picked.language!.isNotEmpty)
                ? picked.language
                : primaryLang,
          ));
        } else {
          break;
        }
      }

      // 5. Apply Intelligent 100% On-Device Shuffle Reordering on auto-suggestions, leaving user queue intact
      List<Song> finalAutoUpcoming = interleaved;
      if (interleaved.length > 2) {
        final orderedIds = ApiClient.onDeviceSmartShuffle(interleaved, userSeed);
        finalAutoUpcoming = _reorderQueueByIds(interleaved, orderedIds);
      }

      final List<Song> fullUpcoming = [...userQueueTracks, ...finalAutoUpcoming];
      queueHandler!.replaceUpcomingQueue(fullUpcoming);
    } catch (e) {
      debugPrint('[SmartShuffleController] Ingestion error: $e');
    } finally {
      _isIngesting = false;
    }
  }

  /// Reorders queue according to ordered ID list while preserving any unmatched songs
  List<Song> _reorderQueueByIds(List<Song> queue, List<String> orderedIds) {
    final map = {for (final s in queue) s.id: s};
    final List<Song> result = [];
    for (final id in orderedIds) {
      final song = map.remove(id);
      if (song != null) result.add(song);
    }
    result.addAll(map.values);
    return result;
  }

  /// Auto-populates Up Next when the user starts a fresh queue with a single song
  Future<void> populateUpNextForNewQueue(Song seedSong) async {
    if (queueHandler == null || _isIngesting) return;
    _isIngesting = true;
    try {
      final strategy = NextTrackStrategyFactory.getStrategy(SettingsManager.nextTrackStrategy);
      final tracks = await strategy.getUpcomingTracks(
        seedSong: seedSong,
        queue: queueHandler!.queue,
        history: HistoryManager.getHistory(),
        count: 8,
      );

      if (tracks.isNotEmpty && queueHandler != null && queueHandler!.queue.isNotEmpty) {
        await queueHandler!.addAutoSuggestions(tracks);
      }
    } catch (e) {
      debugPrint('[SmartShuffleController] populateUpNextForNewQueue error: $e');
    } finally {
      _isIngesting = false;
    }
  }

  /// Auto-refill upcoming queue when 1 or fewer upcoming tracks remain
  Future<void> autoRefillUpcoming({int count = 5}) async {
    if (queueHandler == null || _isIngesting) return;
    final current = queueHandler!.currentSong;
    if (current == null) return;

    _isIngesting = true;
    try {
      final strategy = NextTrackStrategyFactory.getStrategy(SettingsManager.nextTrackStrategy);
      final tracks = await strategy.getUpcomingTracks(
        seedSong: current,
        queue: queueHandler!.queue,
        history: HistoryManager.getHistory(),
        count: count,
      );

      if (tracks.isNotEmpty && queueHandler != null && queueHandler!.queue.isNotEmpty) {
        await queueHandler!.addAutoSuggestions(tracks);
      }
    } catch (e) {
      debugPrint('[SmartShuffleController] autoRefillUpcoming error: $e');
    } finally {
      _isIngesting = false;
    }
  }

  void dispose() {
    SleepTimerService.instance.isActiveNotifier.removeListener(_onSleepTimerStateChanged);
    queueHandler?.currentIndexNotifier.removeListener(_onQueueProgress);
    queueHandler?.queueNotifier.removeListener(_onQueueProgress);
    modeNotifier.dispose();
  }
}
