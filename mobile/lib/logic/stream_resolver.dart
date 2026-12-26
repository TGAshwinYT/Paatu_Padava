import '../services/audio/smart_gapless_precacher.dart';
import 'dart:async';
import 'dart:io';
import '../domain/models/song.dart';
import '../domain/models/track_entity.dart';
import '../domain/models/app_error.dart';
import '../services/platform/error_handler.dart';
import '../services/platform/app_logger.dart';
import '../services/youtube_client.dart';
import '../services/network/saavn_client.dart';
import '../services/storage/download_manager.dart';
import '../services/storage/playlist_track_replacer.dart';
import '../services/network/dynamic_scraper_config_service.dart';
import 'stream/stream_cache_store.dart';
import 'stream/stream_match_utils.dart';
import 'stream/stream_proxy_client.dart';

export 'stream/stream_cache_store.dart' show StreamCacheEntry;

/// Abstract contract for audio stream URL resolution.
/// Decouples queue management from provider-specific extraction, timeouts, and fallbacks.
abstract class StreamResolver {
  factory StreamResolver({
    YoutubeClient? youtubeClient,
    SaavnClient? saavnClient,
  }) = DefaultStreamResolver;

  Future<String?> resolve(dynamic track, {bool forceSaavnFallback = false, bool forceYouTubeFallback = false});
  Future<String?> resolveStreamUrl(Song song, {bool forceSaavnFallback = false, bool forceYouTubeFallback = false});
  AppError? get lastResolutionError;
  bool verifyAudioMatch(Song candidate, Song target);
  void invalidate(String songId);
  bool isExpired(String songId);

  /// Static helper for audio match verification (can be used directly across the app)
  static bool verifyMatch(Song candidate, Song target) =>
      DefaultStreamResolver.verifyMatch(candidate, target);
}

/// Production implementation of [StreamResolver] handling multi-tier resolution:
/// 1. Direct provider extraction (YouTube / JioSaavn)
/// 2. Cross-provider fallback matching with audio verification
/// 3. Resilient timeout management
/// 4. 3-hour TTL in-memory stream cache (Spotify/YT Music model) with O(1) LRU eviction
class DefaultStreamResolver implements StreamResolver {
  static final DefaultStreamResolver instance = DefaultStreamResolver();
  static final YoutubeClient sharedYoutubeClient = YoutubeClient();

  final YoutubeClient _youtubeClient;
  AppError? _lastResolutionError;

  @override
  AppError? get lastResolutionError => _lastResolutionError;

  DefaultStreamResolver({
    YoutubeClient? youtubeClient,
    SaavnClient? saavnClient,
  })  : _youtubeClient = youtubeClient ?? sharedYoutubeClient;

  static const Duration _overallTimeout = Duration(seconds: 16);
  static const Duration _stageTimeout = Duration(seconds: 3);
  static const Duration cacheTtl = StreamCacheStore.cacheTtl;

  static int _activeResolutionCount = 0;
  static Completer<void>? _idleCompleter;

  static bool get isResolving => _activeResolutionCount > 0;

  /// Defers non-urgent background home-feed work until active song resolution finishes
  /// (bounded by [maxWait] so home feed hydration never stalls).
  static Future<void> waitForIdleResolution({Duration maxWait = const Duration(milliseconds: 800)}) async {
    if (_activeResolutionCount <= 0) return;
    _idleCompleter ??= Completer<void>();
    await Future.any<void>([
      _idleCompleter!.future,
      Future<void>.delayed(maxWait),
    ]);
  }

  static Future<bool> init() => StreamCacheStore.init();

  /// Retrieves persistent stream mapping (e.g. 'saavn:pid' or 'youtube:ytId') for instant repeat play
  static String? getResolvedMapping(String songId) =>
      StreamCacheStore.getResolvedMapping(songId);

  /// Persists stream mapping to avoid repeating fuzzy searches on subsequent plays
  static void saveResolvedMapping(String songId, String mapping) =>
      StreamCacheStore.saveResolvedMapping(songId, mapping);

  /// High-integrity HTTP headers for Googlevideo CDN streams (Range + modern User-Agent)
  static Map<String, String> get streamingHeaders => YouTubeClient.streamingHeaders;

  /// Caches a resolved stream URL with O(1) LRU insertion and a 3-hour TTL
  static void cacheStream(
    String songId,
    String url, {
    Duration ttl = cacheTtl,
    String source = 'unknown',
    int? expectedGlobalGen,
    int? expectedSongGen,
  }) =>
      StreamCacheStore.cacheStream(
        songId,
        url,
        ttl: ttl,
        source: source,
        expectedGlobalGen: expectedGlobalGen,
        expectedSongGen: expectedSongGen,
      );

  static String? getLastTrace(String songId) => StreamCacheStore.getLastTrace(songId);
  static void recordTrace(String songId, String trace) =>
      StreamCacheStore.recordTrace(songId, trace);

  static String? getCachedStream(String songId) => StreamCacheStore.getCachedStream(songId);

  /// Invalidates cached stream URL for a given song in O(1) time (e.g. on playback error / HTTP 403)
  static void invalidateStream(String songId) => StreamCacheStore.invalidateStream(songId);

  /// Clears entire stream cache in O(1) time
  static void clearCache() => StreamCacheStore.clearCache();

  /// Checks if a song's cached stream has expired
  static bool isStreamExpired(String songId) => StreamCacheStore.isStreamExpired(songId);

  @override
  void invalidate(String songId) => invalidateStream(songId);

  @override
  bool isExpired(String songId) => isStreamExpired(songId);

  static Future<void> prewarm(List<TrackEntity> tracks, {int limit = 3}) =>
      prewarmSongs(tracks.map((t) => t.toSong()).toList(), limit: limit, precacheFirst: false);

  /// Silently resolves stream URLs for top songs and speculatively precaches #1 track header.
  static Future<void> prewarmSongs(List<Song> songs, {int limit = 3, bool precacheFirst = true}) async {
    final toPrewarm = songs.take(limit).toList();
    final resolver = DefaultStreamResolver.instance;
    await Future.wait(
      toPrewarm.map((s) async {
        try {
          if (getCachedStream(s.id) == null) {
            final url = await resolver.resolveStreamUrl(s).timeout(const Duration(seconds: 4), onTimeout: () => null);
            if (precacheFirst && url != null && url.isNotEmpty && songs.isNotEmpty && s.id == songs.first.id) {
              SmartGaplessPrecacher.instance.precacheTrackHeader(s, resolver: resolver);
            }
          }
        } catch (e) {
          AppLogger.debug('StreamResolver', 'Handled exception: $e');
        }
      }),
    );
  }

  @override
  Future<String?> resolve(dynamic track, {bool forceSaavnFallback = false, bool forceYouTubeFallback = false}) async {
    if (track is Song) {
      return resolveStreamUrl(track, forceSaavnFallback: forceSaavnFallback, forceYouTubeFallback: forceYouTubeFallback);
    } else if (track is TrackEntity) {
      final s = track.toSong();
      final u = await resolveStreamUrl(s, forceSaavnFallback: forceSaavnFallback, forceYouTubeFallback: forceYouTubeFallback);
      if (s.source == 'saavn') {
        track.source = 'saavn';
      } else if (s.source == 'youtube') {
        track.source = 'youtube';
      }
      return u;
    }
    return null;
  }

  @override
  Future<String?> resolveStreamUrl(Song song, {bool forceSaavnFallback = false, bool forceYouTubeFallback = false}) async {
    // 0. Check DownloadManager local file path first for offline playback
    if (song.localFilePath != null && File(song.localFilePath!).existsSync()) {
      return song.localFilePath;
    }
    final offlinePath = DownloadManager.getLocalFilePath(song.id);
    if (offlinePath != null && File(offlinePath).existsSync()) {
      song.localFilePath = offlinePath;
      return offlinePath;
    }

    // Return Audius stream URL directly without stripping or re-requesting
    if (song.source == 'audius' && song.streamUrl != null && song.streamUrl!.isNotEmpty) {
      cacheStream(song.id, song.streamUrl!, source: 'audius');
      return song.streamUrl;
    }

    // Fast path: Check persistent stream mapping from previous play
    if (!forceSaavnFallback && !forceYouTubeFallback) {
      final savedMapping = getResolvedMapping(song.id);
      if (savedMapping != null) {
        final colonIdx = savedMapping.indexOf(':');
        if (colonIdx > 0) {
          final src = savedMapping.substring(0, colonIdx);
          final targetId = savedMapping.substring(colonIdx + 1);
          if (src == 'saavn') {
            try {
              final sw = Stopwatch()..start();
              final directSong = await SaavnClient.getSongDetails(targetId).timeout(_stageTimeout, onTimeout: () => null);
              if (directSong != null && directSong.streamUrl != null && directSong.streamUrl!.contains('saavncdn.com')) {
                if (!verifyMatch(directSong, song)) {
                  AppLogger.log('StreamResolver', 'Saved mapping saavn:$targetId failed verification for "${song.title}"; deleting');
                  StreamCacheStore.deleteResolvedMapping(song.id);
                } else {
                  AppLogger.log('StreamResolver', 'using saved mapping saavn:$targetId for "${song.title}"');
                  AppLogger.log('StreamResolver', 'resolved via saved mapping saavn:$targetId in ${sw.elapsedMilliseconds}ms for "${song.title}"');
                  song.source = 'saavn';
                  song.streamUrl = directSong.streamUrl;
                  cacheStream(song.id, directSong.streamUrl!, source: 'saavn');
                  return directSong.streamUrl;
                }
              }
            } catch (e) {
      AppLogger.debug('StreamResolver', 'Handled exception: $e');
    }
          } else if (src == 'youtube') {
            try {
              final sw = Stopwatch()..start();
              final ytUrl = await _youtubeClient
                  .getStreamUrl(targetId, title: song.title, artist: song.artist)
                  .timeout(const Duration(seconds: 10), onTimeout: () => null);
              if (ytUrl != null && ytUrl.isNotEmpty) {
                AppLogger.log('StreamResolver', 'using saved mapping youtube:$targetId for "${song.title}"');
                AppLogger.log('StreamResolver', 'resolved via saved mapping youtube:$targetId in ${sw.elapsedMilliseconds}ms for "${song.title}"');
                song.source = 'youtube';
                song.streamUrl = ytUrl;
                cacheStream(song.id, ytUrl, source: 'youtube');
                return ytUrl;
              }
            } catch (e) {
      AppLogger.debug('StreamResolver', 'Handled exception: $e');
    }
          }
        }
      }
    }

    // Check in-memory stream cache (3-hour TTL) unless forceSaavnFallback or forceYouTubeFallback is true
    if (!forceSaavnFallback && !forceYouTubeFallback) {
      final cached = getCachedStream(song.id);
      if (cached != null && cached.isNotEmpty) {
        AppLogger.log(
          'StreamResolver',
          'resolved via stream cache (${song.source}) in 0ms for "${song.title}" [id=${song.id}]',
        );
        song.streamUrl = cached;
        return cached;
      }

      // If an identical request is already in-flight, share it instead of firing duplicate network requests
      final inFlight = StreamCacheStore.inFlightResolutions[song.id];
      if (inFlight != null) {
        final sw = Stopwatch()..start();
        final sharedUrl = await inFlight;
        if (sharedUrl != null && sharedUrl.isNotEmpty) {
          song.streamUrl = sharedUrl;
          AppLogger.log(
            'StreamResolver',
            'resolved via in-flight shared resolution (${song.source}) in ${sw.elapsedMilliseconds}ms for "${song.title}"',
          );
        }
        return sharedUrl;
      }
    }

    final capturedGen = StreamCacheStore.captureGeneration(song.id);

    final future = () async {
      _activeResolutionCount++;
      final sw = Stopwatch()..start();
      final deadline = DateTime.now().add(_overallTimeout);
      AppLogger.log(
        'StreamResolver',
        'Resolving fresh stream for: "${song.title}" (${song.artist}) [source=${song.source}, id=${song.id}, forceSaavn=$forceSaavnFallback, forceYouTube=$forceYouTubeFallback]',
      );

      try {
        final url = await _resolveStreamUrlInternal(
          song,
          forceSaavnFallback: forceSaavnFallback,
          forceYouTubeFallback: forceYouTubeFallback,
          deadline: deadline,
        ).timeout(_overallTimeout);
        sw.stop();
        if (url != null && url.isNotEmpty) {
          _lastResolutionError = null;
          if (url.contains('saavncdn.com')) {
            song.source = 'saavn';
          }
          cacheStream(
            song.id,
            url,
            source: song.source,
            expectedGlobalGen: capturedGen.$1,
            expectedSongGen: capturedGen.$2,
          );
          song.streamUrl = url;
          final host = Uri.tryParse(url)?.host ?? 'unknown';
          AppLogger.log('StreamResolver', 'resolved via ${song.source} ($host) in ${sw.elapsedMilliseconds}ms for "${song.title}"');
        } else {
          _lastResolutionError = AppError.songUnavailable(song.title);
          AppLogger.log('StreamResolver', 'failed because all providers returned empty after ${sw.elapsedMilliseconds}ms for "${song.title}"');
        }
        return url;
      } on TimeoutException {
        sw.stop();
        _lastResolutionError = AppError.timeout(debugDetails: 'Stream resolution timed out for "${song.title}"');
        AppLogger.log('StreamResolver', 'failed because overall timeout (${_overallTimeout.inSeconds}s) after ${sw.elapsedMilliseconds}ms for "${song.title}"');
        return null;
      } catch (e, stack) {
        sw.stop();
        _lastResolutionError = ErrorHandler.resolve(e, stackTrace: stack, context: 'StreamResolver.resolveStreamUrl for "${song.title}"');
        AppLogger.recordError(e, stack, context: 'StreamResolver.resolveStreamUrl for "${song.title}" (${sw.elapsedMilliseconds}ms)');
        return null;
      } finally {
        _activeResolutionCount = (_activeResolutionCount - 1).clamp(0, 999);
        if (_activeResolutionCount == 0 && _idleCompleter != null && !_idleCompleter!.isCompleted) {
          _idleCompleter!.complete();
          _idleCompleter = null;
        }
      }
    }();

    if (!forceSaavnFallback && !forceYouTubeFallback) {
      StreamCacheStore.inFlightResolutions[song.id] = future;
    }

    try {
      return await future;
    } finally {
      if (!forceSaavnFallback &&
          !forceYouTubeFallback &&
          identical(StreamCacheStore.inFlightResolutions[song.id], future)) {
        StreamCacheStore.inFlightResolutions.remove(song.id);
      }
    }
  }

  /// Extracts the base title before delimiters (-, |, /, (, [) and strips parentheticals/noise.
  /// If the title starts with the artist name (e.g. "Bleachers - Merry Christmas..."), the song title after '-' is extracted.
  static String extractCleanBaseTitle(String title, [String? artist]) =>
      StreamMatchUtils.extractCleanBaseTitle(title, artist);

  /// Extracts the primary artist name/word (e.g. "Anirudh")
  static String extractFirstArtist(String artist) =>
      StreamMatchUtils.extractFirstArtist(artist);

  /// Extracts title only (retaining subtitle after '-' if present, but stripping parentheticals and noise)
  static String extractCleanTitleOnly(String title) =>
      StreamMatchUtils.extractCleanTitleOnly(title);

  /// Strips noise keywords, bracketed video tags, and delimiters from YouTube titles
  /// to form an optimal query for JioSaavn Smart Replace.
  static String cleanYouTubeTitle(String title, String artist) =>
      StreamMatchUtils.cleanYouTubeTitle(title, artist);

  /// Checks if track is a long-form jukebox, compilation, or full album mix (> 10 minutes or keyword match).
  /// These must bypass Saavn single-track fuzzy matching and stream directly from YouTube InnerTube.
  static bool isLongFormOrCompilation(Song song) =>
      StreamMatchUtils.isLongFormOrCompilation(song);

  Future<String?> _resolveViaSaavn(Song song, {required String cleanTitleOnly}) async {
    // ── STAGE 0 (Direct JioSaavn PID Details Lookup <150ms) ──
    if (song.source == 'saavn' || (!song.id.startsWith('cat_') && song.id.length != 11)) {
      try {
        final directSong = await SaavnClient.getSongDetails(song.id).timeout(_stageTimeout, onTimeout: () => null);
        if (directSong != null && directSong.streamUrl != null && directSong.streamUrl!.contains('saavncdn.com')) {
          AppLogger.log('StreamResolver', 'Direct Saavn PID details resolved for "${song.title}": ${directSong.streamUrl}');
          song.source = 'saavn';
          song.streamUrl = directSong.streamUrl;
          if (directSong.duration > 0 && song.duration == 0) {
            song.duration = directSong.duration;
          }
          saveResolvedMapping(song.id, 'saavn:${song.id}');
          return directSong.streamUrl;
        }
      } catch (e) {
        AppLogger.log('StreamResolver', 'Direct Saavn PID details notice for ${song.id}: $e');
      }
    }

    // ── STAGE A (Exact Clean Title + Primary Artist on Saavn) ──
    final cleanBase = extractCleanBaseTitle(song.title, song.artist);
    final firstArtist = extractFirstArtist(song.artist);
    final queryA = '$cleanBase $firstArtist'.trim();
    if (queryA.isNotEmpty) {
      try {
        AppLogger.log('StreamResolver', 'Stage A search on Saavn: "$queryA"');
        final saavnMatchesA = await SaavnClient.search(queryA, limit: 5, language: 'all')
            .timeout(_stageTimeout, onTimeout: () => <Song>[]);
        for (final match in saavnMatchesA) {
          if (match.streamUrl != null && match.streamUrl!.contains('saavncdn.com')) {
            final maxDurDiff = song.source == 'youtube' ? 45 : 20;
            if (song.duration > 0 && match.duration > 0 && (song.duration - match.duration).abs() > maxDurDiff) {
              continue;
            }
            if (!verifyMatch(match, song)) {
              continue;
            }
            AppLogger.log('StreamResolver', 'Stage A matched for "${song.title}": "${match.title}" -> ${match.streamUrl}');
            song.source = 'saavn';
            song.streamUrl = match.streamUrl;
            saveResolvedMapping(song.id, 'saavn:${match.id}');
            return match.streamUrl;
          }
        }
      } catch (e) {
        AppLogger.log('StreamResolver', 'Stage A notice: $e');
      }
    }

    // ── STAGE B (Title-Only Search on Saavn) ──
    if (cleanTitleOnly.isNotEmpty) {
      try {
        AppLogger.log('StreamResolver', 'Stage B search on Saavn: "$cleanTitleOnly"');
        final saavnMatchesB = await SaavnClient.search(cleanTitleOnly, limit: 5, language: 'all')
            .timeout(_stageTimeout, onTimeout: () => <Song>[]);
        for (final match in saavnMatchesB) {
          if (match.streamUrl != null && match.streamUrl!.contains('saavncdn.com')) {
            final maxDurDiff = song.source == 'youtube' ? 45 : 20;
            if (song.duration > 0 && match.duration > 0 && (song.duration - match.duration).abs() > maxDurDiff) {
              continue;
            }
            if (!verifyMatch(match, song)) {
              continue;
            }
            AppLogger.log('StreamResolver', 'Stage B matched for "${song.title}": "${match.title}" -> ${match.streamUrl}');
            song.source = 'saavn';
            song.streamUrl = match.streamUrl;
            saveResolvedMapping(song.id, 'saavn:${match.id}');
            return match.streamUrl;
          }
        }
      } catch (e) {
        AppLogger.log('StreamResolver', 'Stage B notice: $e');
      }
    }

    return null;
  }

  /// Searches for a verified alternate YouTube upload when [failedVideoId] is
  /// Searches for a verified alternate YouTube upload when the primary video ID is
  /// age-gated, region-locked, or otherwise unplayable.
  Future<String?> findAlternateYouTubeVideoId(
    Song song, {
    required String failedVideoId,
    Future<List<Song>> Function(String query, {int limit})? searchFn,
  }) async {
    final cleanTitle = extractCleanTitleOnly(song.title).trim();
    if (cleanTitle.isEmpty) return null;
    final fetcher = searchFn ??
        ((String q, {int limit = 6}) async =>
            (await YouTubeClient.searchTracks(q, limit: limit))
                .map((t) => t.toSong())
                .toList());

    final queries = <String>[
      if (song.primaryArtist.trim().isNotEmpty) '$cleanTitle ${song.primaryArtist} audio',
      cleanTitle,
      '$cleanTitle song',
    ];

    final bool primaryDead = YouTubeClient.isKnownUnplayable(failedVideoId);
    final normTarget = StreamMatchUtils.normalizeForComparison(cleanTitle);
    final targetWords = normTarget.split(' ').where((w) => w.length > 2).toSet();

    for (final query in queries) {
      final candidates = await fetcher(query, limit: 6)
          .timeout(const Duration(seconds: 4), onTimeout: () => const <Song>[]);
      Song? relaxedMatch;
      for (final c in candidates) {
        if (c.id.length != 11 || c.id == failedVideoId) continue;
        if (YouTubeClient.isKnownUnplayable(c.id)) continue;
        if (StreamMatchUtils.hasVariantMismatch(c.title, song.title) ||
            StreamMatchUtils.hasCrossScriptMismatch(song.title, c.title)) {
          continue;
        }
        if (song.duration > 0 &&
            c.duration > 0 &&
            (c.duration - song.duration).abs() > 45) {
          continue;
        }
        if (verifyAudioMatch(c, song)) {
          return c.id;
        }
        if (primaryDead && relaxedMatch == null && targetWords.isNotEmpty) {
          final normCand = StreamMatchUtils.normalizeForComparison(c.title);
          final candWords = normCand.split(' ').where((w) => w.length > 2).toSet();
          final overlap = targetWords.intersection(candWords).length / targetWords.length;
          final wholeTokenMatch = normTarget.isNotEmpty &&
              RegExp('(?:^|\\s)${RegExp.escape(normTarget)}(?:\\s|\$)').hasMatch(normCand);
          if (wholeTokenMatch || overlap >= 0.75) {
            relaxedMatch = c;
          }
        }
      }
      if (relaxedMatch != null) {
        return relaxedMatch.id;
      }
    }
    return null;
  }

  Future<String?> _resolveViaYouTube(Song song, {String? targetVideoId, DateTime? deadline}) async {
    Duration budgetRemaining(Duration maxCap) {
      if (deadline == null) return maxCap;
      final rem = deadline.difference(DateTime.now());
      if (rem <= Duration.zero) return Duration.zero;
      return rem < maxCap ? rem : maxCap;
    }

    try {
      AppLogger.log('StreamResolver', 'Stage C direct YouTube stream for: ${song.id}');
      String? ytVideoId = targetVideoId ?? ((song.source == 'youtube' && song.id.length == 11) ? song.id : null);
      if (ytVideoId == null) {
        final searchBudget = budgetRemaining(const Duration(seconds: 4));
        if (searchBudget > const Duration(milliseconds: 500)) {
          ytVideoId = await YouTubeClient.resolveVideoIdForSong(song)
              .timeout(searchBudget, onTimeout: () => null);
        }
      }
      if (ytVideoId != null && ytVideoId.isNotEmpty) {
        String? resolvedId;
        String? ytUrl;
        if (!YouTubeClient.isKnownUnplayable(ytVideoId)) {
          final primaryBudget = budgetRemaining(const Duration(seconds: 9));
          if (primaryBudget > const Duration(milliseconds: 500)) {
            ytUrl = await _youtubeClient
                .getStreamUrl(ytVideoId, title: song.title, artist: song.artist, timeout: primaryBudget)
                .timeout(primaryBudget, onTimeout: () => null);
            if (ytUrl != null && ytUrl.isNotEmpty) {
              resolvedId = ytVideoId;
            }
          }
        } else {
          AppLogger.log('StreamResolver',
              'Stage C skipped primary $ytVideoId — known unplayable (${YouTubeClient.unplayableReason(ytVideoId)}).');
        }

        final altBudget = budgetRemaining(
          YouTubeClient.isKnownUnplayable(ytVideoId)
              ? const Duration(seconds: 8)
              : const Duration(seconds: 6),
        );
        if ((ytUrl == null || ytUrl.isEmpty) && altBudget > const Duration(seconds: 2)) {
          final altId = await findAlternateYouTubeVideoId(
            song,
            failedVideoId: ytVideoId,
          ).timeout(altBudget, onTimeout: () => null);
          if (altId != null) {
            final altStreamBudget = budgetRemaining(const Duration(seconds: 5));
            if (altStreamBudget > const Duration(milliseconds: 500)) {
              AppLogger.log('StreamResolver',
                  'Stage C trying verified alternate upload $altId for "${song.title}"');
              final altUrl = await _youtubeClient
                  .getStreamUrl(altId, title: song.title, artist: song.artist, timeout: altStreamBudget)
                  .timeout(altStreamBudget, onTimeout: () => null);
              if (altUrl != null && altUrl.isNotEmpty) {
                ytUrl = altUrl;
                resolvedId = altId;
                if (YouTubeClient.isKnownUnplayable(ytVideoId)) {
                  unawaited(PlaylistTrackReplacer.replaceTrackInLocalPlaylists(
                    ytVideoId,
                    song.copyWith(id: altId, source: 'youtube', streamUrl: ''),
                  ));
                }
              }
            }
          }
        }

        if (ytUrl != null && ytUrl.isNotEmpty && resolvedId != null) {
          song.source = 'youtube';
          song.streamUrl = ytUrl;
          saveResolvedMapping(song.id, 'youtube:$resolvedId');
          return ytUrl;
        }
      }
    } catch (e) {
      AppLogger.log('StreamResolver', 'Stage C direct YouTube notice: $e');
    }
    return null;
  }

  Future<String?> _resolveStreamUrlInternal(
    Song song, {
    bool forceSaavnFallback = false,
    bool forceYouTubeFallback = false,
    DateTime? deadline,
  }) async {
    if (song.source == 'audius') {
      return song.streamUrl;
    }

    // Direct Saavn stream if already decrypted and valid
    if (!forceSaavnFallback &&
        !forceYouTubeFallback &&
        song.streamUrl != null &&
        song.streamUrl!.contains('saavncdn.com') &&
        !isStreamExpired(song.id)) {
      song.source = 'saavn';
      return song.streamUrl;
    }

    final cleanTitleOnly = extractCleanTitleOnly(song.title);
    final bool isCompilation = isLongFormOrCompilation(song);
    final bool shouldPrioritizeYouTube = forceYouTubeFallback ||
        (!forceSaavnFallback &&
            (song.source == 'youtube' || (isCompilation && song.duration > 600)));

    if (shouldPrioritizeYouTube) {
      AppLogger.log(
        'StreamResolver',
        forceYouTubeFallback
            ? 'Bypassing Saavn search: forceYouTubeFallback is true for "${song.title}". Direct YouTube extraction prioritized.'
            : song.source == 'youtube'
                ? 'Bypassing Saavn hedge: source=youtube for "${song.title}". Direct YouTube extraction prioritized.'
                : 'Bypassing Saavn Stage A/B search: "${song.title}" is a long-form compilation (${song.duration}s). Direct YouTube extraction prioritized.',
      );
      final ytUrl = await _resolveViaYouTube(song, deadline: deadline);
      if (ytUrl != null && ytUrl.isNotEmpty) {
        return ytUrl;
      }
      // Silent Fallback Rescue on Saavn
      final saavnUrl = await _resolveViaSaavn(song, cleanTitleOnly: cleanTitleOnly);
      if (saavnUrl != null && saavnUrl.isNotEmpty) {
        return saavnUrl;
      }
    } else if (forceSaavnFallback) {
      AppLogger.log('StreamResolver', 'forceSaavnFallback is true; skipping YouTube stages for ${song.id}');
      final saavnUrl = await _resolveViaSaavn(song, cleanTitleOnly: cleanTitleOnly);
      if (saavnUrl != null && saavnUrl.isNotEmpty) {
        return saavnUrl;
      }
    } else {
      // ── Parallel Race (Saavn + YouTube at 0ms; brief 150ms preference for 320k Saavn) ──
      final String? knownYtId = (song.source == 'youtube' && song.id.length == 11) ? song.id : null;
      if (knownYtId != null && YouTubeClient.isKnownUnplayable(knownYtId)) {
        AppLogger.log('StreamResolver',
            'Hedged race bypassed for "${song.title}" — $knownYtId is permanently unplayable. Fast-routing to Saavn.');
        final saavnUrl = await _resolveViaSaavn(song, cleanTitleOnly: cleanTitleOnly);
        if (saavnUrl != null && saavnUrl.isNotEmpty) return saavnUrl;
      } else {
      final completer = Completer<String?>();
      var saavnDone = false;
      var ytDone = false;
      String? saavnResult;
      String? ytResult;
      Future<String?>? ytFuture;
      late final Future<String?> saavnFuture;

      final ytSong = song.copyWith();
      void launchYouTube() {
        if (ytFuture != null || completer.isCompleted) return;
        ytFuture = _resolveViaYouTube(ytSong, deadline: deadline).then((res) async {
          ytDone = true;
          ytResult = res;
          if (res != null && res.isNotEmpty && !saavnDone) {
            await Future.any<Object?>([saavnFuture, Future.delayed(const Duration(milliseconds: 150))]);
          }
          if (!completer.isCompleted) {
            if (saavnResult != null && saavnResult!.isNotEmpty) {
              completer.complete(saavnResult);
            } else if (res != null && res.isNotEmpty) {
              completer.complete(res);
            } else if (saavnDone) {
              completer.complete(null);
            }
          }
          return res;
        }).catchError((e) {
          ytDone = true;
          if (saavnDone && !completer.isCompleted) {
            completer.complete(saavnResult);
          }
          return null;
        });
      }

      final saavnSong = song.copyWith();
      saavnFuture = _resolveViaSaavn(saavnSong, cleanTitleOnly: cleanTitleOnly).then((res) {
        saavnDone = true;
        saavnResult = res;
        if (res != null && res.isNotEmpty && !completer.isCompleted) {
          completer.complete(res);
        } else {
          launchYouTube();
          if (ytDone && !completer.isCompleted) {
            completer.complete(ytResult);
          }
        }
        return res;
      }).catchError((e) {
        saavnDone = true;
        launchYouTube();
        if (ytDone && !completer.isCompleted) {
          completer.complete(ytResult);
        }
        return null;
      });

      // Launch YouTube immediately at 0ms alongside Saavn to eliminate cold-start wait.
      launchYouTube();

      Future<String?> waitFallback() async {
        try {
          await saavnFuture;
          if (ytFuture != null) {
            await ytFuture!.catchError((_) => null);
          }
        } catch (e) {
          AppLogger.debug('StreamResolver', 'Fallback wait notice: $e');
        }
        if (completer.isCompleted) return completer.future;
        return saavnResult ?? ytResult;
      }

      final firstResult = await Future.any<String?>([
        completer.future,
        waitFallback(),
      ]);
      if (firstResult != null && firstResult.isNotEmpty) {
        if (firstResult == saavnResult) {
          song.source = saavnSong.source;
          song.streamUrl = firstResult;
        } else if (firstResult == ytResult) {
          song.source = ytSong.source;
          song.streamUrl = firstResult;
        }
      }

      if (ytFuture != null) {
        unawaited(ytFuture!.catchError((_) => null));
      }
      if (firstResult != null && firstResult.isNotEmpty) {
        return firstResult;
      }
    }
  }

    // ── STAGE D (Backend Stream Proxy fallback) ──
    if (DynamicScraperConfigService.isBackendResolverEnabled) {
      try {
        const backendTimeout = Duration(seconds: 9);
        AppLogger.log('StreamResolver', 'Stage D backend stream proxy for: ${song.id}');
        final proxyUrl = await StreamProxyClient.queryBackendStreamProxy(
          song.id,
          cleanTitleOnly,
          song.artist,
          backendTimeout,
        ).timeout(backendTimeout, onTimeout: () => null);
        if (proxyUrl != null && proxyUrl.isNotEmpty) {
          AppLogger.log('StreamResolver', 'Stage D backend stream proxy succeeded for: ${song.id}');
          song.streamUrl = proxyUrl;
          cacheStream(song.id, proxyUrl, source: 'backend');
          return proxyUrl;
        }
        AppLogger.log('StreamResolver', 'Stage D backend stream proxy returned empty for: ${song.id}');
      } catch (e) {
        AppLogger.log('StreamResolver', 'Stage D proxy notice: $e');
      }
    }

    return null;
  }

  @override
  bool verifyAudioMatch(Song candidate, Song target) {
    return verifyMatch(candidate, target);
  }

  /// Static helper for audio match verification (can be used directly across the app)
  static bool verifyMatch(Song candidate, Song target) =>
      StreamMatchUtils.verifyMatch(candidate, target);

  static String normalizeForComparison(String text) =>
      StreamMatchUtils.normalizeForComparison(text);
}
