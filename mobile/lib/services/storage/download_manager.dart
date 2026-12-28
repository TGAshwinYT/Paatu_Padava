import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import '../../domain/models/song.dart';
import '../../domain/models/app_error.dart';
import '../../domain/models/lyrics_state.dart';
import '../network/lyrics_client.dart';
import '../network/saavn_client.dart';
import 'settings_manager.dart';
import '../youtube/youtube_chunk_proxy.dart';
import '../youtube_client.dart';
import '../platform/error_handler.dart';
import '../../core/dsa/bloom_filter.dart';
import '../platform/app_logger.dart';
import '../network/des_decrypt.dart';
import '../network/connectivity_service.dart';
import 'favorites_manager.dart';
import 'playlist_manager.dart';
import 'download_dedup_helper.dart';
import '../../logic/stream_resolver.dart';
import '../network/cover_art_resolver.dart';
import 'catalog_database.dart';
import '../platform/battery_optimization_service.dart';

part 'download_dedup_ext.dart';

/// Lightweight cancellation token for background stream downloads
class DownloadCancelToken {
  bool _isCancelled = false;
  String? _reason;
  bool get isCancelled => _isCancelled;
  String? get reason => _reason;
  void cancel([String? reason]) {
    _isCancelled = true;
    _reason = reason;
  }
}

class DownloadManager {
  static const String boxName = 'offline_songs';
  static const int maxConcurrentDownloads = 4;

  static final HttpClient _httpClient = HttpClient()
    ..maxConnectionsPerHost = 6
    ..idleTimeout = const Duration(seconds: 15)
    ..connectionTimeout = const Duration(seconds: 10);
  static final ValueNotifier<Map<String, double>> activeDownloads = ValueNotifier({});
  static final ValueNotifier<Map<String, AppError>> downloadErrorsNotifier = ValueNotifier({});
  static final ValueNotifier<List<Song>> downloadedSongsNotifier = ValueNotifier<List<Song>>([]);
  static final ValueNotifier<int> queueLengthNotifier = ValueNotifier<int>(0);

  static AppError? getDownloadError(String songId) => downloadErrorsNotifier.value[songId];

  static void _recordDownloadError(String songId, AppError err) {
    final map = Map<String, AppError>.from(downloadErrorsNotifier.value);
    map[songId] = err;
    downloadErrorsNotifier.value = map;
  }

  static void _clearDownloadError(String songId) {
    if (downloadErrorsNotifier.value.containsKey(songId)) {
      final map = Map<String, AppError>.from(downloadErrorsNotifier.value);
      map.remove(songId);
      downloadErrorsNotifier.value = map;
    }
  }

  // Managed Concurrency Queue
  static final List<Song> _downloadQueue = [];
  static final Set<String> _activeDownloadSongIds = {};
  static final Map<String, DownloadCancelToken> _cancelTokens = {};

  // Space-efficient O(1) Bloom Filter gate (p < 0.005) for zero-cost membership checking
  static final BloomFilter _downloadBloomFilter = BloomFilter(
    expectedElements: 5000,
    falsePositiveProbability: 0.005,
  );

  static void _rebuildBloomFilter() {
    _downloadBloomFilter.clear();
    if (Hive.isBoxOpen(boxName)) {
      for (final key in _box.keys) {
        _downloadBloomFilter.add(key.toString());
      }
    }
  }

  static String? _documentsDirPath;

  static Future<void> init() async {
    try {
      final dir = (Platform.isWindows || Platform.isLinux || Platform.isMacOS)
          ? await getApplicationSupportDirectory()
          : await getApplicationDocumentsDirectory();
      _documentsDirPath = dir.path;
    } catch (e) {
      AppLogger.debug('DownloadManager', 'Handled exception: $e');
    }

    if (!Hive.isBoxOpen(boxName)) {
      await Hive.openBox(boxName);
    }
    _rebuildBloomFilter();
    downloadedSongsNotifier.value = getDownloadedSongs();
    unawaited(deduplicateExistingDownloads());
    unawaited(backfillMissingCovers());
  }

  /// High-performance chunked file downloader with progress reporting and cancellation support
  static Future<void> _downloadFile(
    String url,
    String savePath, {
    Map<String, String>? headers,
    String? stableResumeKey,
    DownloadCancelToken? cancelToken,
    void Function(int received, int total)? onReceiveProgress,
  }) async {
    final uri = Uri.parse(url);
    final file = File(savePath);
    final metaFile = File('$savePath.url');
    final resumeKey = stableResumeKey ??
        '${uri.host}${uri.path}:${uri.queryParameters['itag'] ?? ''}:${uri.queryParameters['clen'] ?? ''}';
    var existingBytes = file.existsSync() ? file.lengthSync() : 0;
    if (existingBytes > 0) {
      final savedKey = metaFile.existsSync() ? metaFile.readAsStringSync().trim() : '';
      if (savedKey != resumeKey) {
        file.deleteSync();
        existingBytes = 0;
      }
    }
    metaFile.writeAsStringSync(resumeKey);

    Future<HttpClientResponse> openResponse(int offset) async {
      final request = await _httpClient.getUrl(uri);
      headers?.forEach((k, v) => request.headers.set(k, v));
      if (offset > 0) {
        request.headers.set('Range', 'bytes=$offset-');
      }
      if (cancelToken?.isCancelled == true) {
        request.abort();
      }
      return request.close();
    }

    if (cancelToken?.isCancelled == true) return;
    var response = await openResponse(existingBytes);
    if (response.statusCode == 416 && existingBytes > 0) {
      try {
        await response.drain<void>();
      } catch (e) {
        AppLogger.debug('DownloadManager', '416 drain notice: $e');
      }
      if (file.existsSync()) file.deleteSync();
      existingBytes = 0;
      response = await openResponse(0);
    }
    if (response.statusCode != 200 && response.statusCode != 206) {
      throw HttpException('Download failed with status ${response.statusCode}', uri: uri);
    }

    final isPartial = response.statusCode == 206;
    final sink = file.openWrite(mode: isPartial ? FileMode.append : FileMode.write);

    final total = isPartial
        ? (response.contentLength > 0 ? response.contentLength + existingBytes : -1)
        : response.contentLength;

    int received = isPartial ? existingBytes : 0;
    bool downloadCompleted = false;

    try {
      await for (final chunk in response) {
        if (cancelToken?.isCancelled == true) {
          break;
        }
        sink.add(chunk);
        received += chunk.length;
        if (total > 0 && onReceiveProgress != null) {
          onReceiveProgress(received, total);
        }
      }
      if (cancelToken?.isCancelled != true && (total <= 0 || received >= total)) {
        downloadCompleted = true;
      }
    } finally {
      await sink.close();
      if (downloadCompleted && metaFile.existsSync()) {
        try {
          metaFile.deleteSync();
        } catch (e) {
          AppLogger.debug('DownloadManager', 'Sidecar cleanup notice for ${metaFile.path}: $e');
        }
      }
    }
  }

  static Box get _box => Hive.box(boxName);

  /// Checks if song is downloaded using O(1) Bloom Filter gate.
  /// If Bloom Filter returns false, the song is 100% guaranteed not downloaded,
  /// avoiding unnecessary Hive and storage lookups.
  static bool isDownloaded(String songId) {
    if (!Hive.isBoxOpen(boxName)) return false;
    if (_downloadBloomFilter.insertedCount != _box.length) {
      _rebuildBloomFilter();
    }
    if (!_downloadBloomFilter.contains(songId)) return false;
    return _box.containsKey(songId);
  }

  static bool isQueuedOrDownloading(String songId) {
    return _activeDownloadSongIds.contains(songId) || _downloadQueue.any((s) => s.id == songId);
  }

  /// Finds an already-downloaded song by exact ID or canonical (title, artist, duration).
  static Song? findDownloadedMatch(Song song) => _findDownloadedMatchImpl(song);

  /// Finds an already-downloaded song matching normalized [title] + [artist] + [durationSeconds].
  static Song? findDownloadedMatchByMeta({
    required String title,
    required String artist,
    int durationSeconds = 0,
  }) =>
      _findDownloadedMatchByMetaImpl(
        title: title,
        artist: artist,
        durationSeconds: durationSeconds,
      );

  /// True when [song] is already downloaded under its own ID or an equivalent canonical ID.
  static bool isSongDownloaded(Song song) =>
      isDownloaded(song.id) || findDownloadedMatch(song) != null;

  /// True when [song] (or an equivalent canonical song) is queued or actively downloading.
  static bool isSongQueuedOrDownloading(Song song) {
    if (isQueuedOrDownloading(song.id)) return true;
    return _activeDownloadSongIds.any((id) {
      final active = downloadedSongsNotifier.value.where((s) => s.id == id).firstOrNull;
      return active != null && DownloadDedupHelper.isSameSong(active, song);
    }) || _downloadQueue.any((s) => DownloadDedupHelper.isSameSong(s, song));
  }

  /// Removes duplicate downloaded songs that share canonical (title, artist, duration).
  static Future<int> deduplicateExistingDownloads() => _deduplicateExistingDownloadsImpl();

  /// Returns downloaded songs from [playlist] not used in other playlists or Liked Songs.
  static List<Song> getOrphanedDownloadsForPlaylist(UserPlaylist playlist) =>
      _getOrphanedDownloadsForPlaylistImpl(playlist);

  /// Deletes multiple downloaded songs by ID.
  static Future<void> deleteSongsByIds(List<String> songIds) =>
      _deleteSongsByIdsImpl(songIds);

  /// Retrieves verified local file path if song is downloaded and file exists on disk
  static String? getLocalFilePath(String songId) {
    if (!Hive.isBoxOpen(boxName)) return null;
    final data = _box.get(songId);
    if (data != null && data is Map) {
      final path = data['localFilePath']?.toString();
      if (path != null && (File(path).existsSync() || (_documentsDirPath != null && File('$_documentsDirPath/offline_audio/${path.split('/').last.split('\\').last}').existsSync()))) {
        return File(path).existsSync() ? path : '$_documentsDirPath/offline_audio/${path.split('/').last.split('\\').last}';
      }
    }
    return null;
  }

  /// Retrieves verified local cover artwork path if downloaded and file exists on disk
  static String? getLocalCoverPath(String songId) {
    final safeName = songId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    if (_documentsDirPath != null) {
      final defaultCover = File('$_documentsDirPath/offline_covers/$safeName.jpg');
      if (defaultCover.existsSync()) return defaultCover.path;
    }
    if (Hive.isBoxOpen(boxName)) {
      final data = _box.get(songId);
      if (data != null && data is Map) {
        var path = data['localCoverPath']?.toString();
        if (path != null && path.startsWith('file://')) {
          try {
            path = Uri.parse(path).toFilePath();
          } catch (e) {
      AppLogger.debug('DownloadManager', 'Handled exception: $e');
    }
        }
        if (path != null && File(path).existsSync()) {
          return path;
        }
        if (path != null && _documentsDirPath != null) {
          final relName = path.split('/').last.split('\\').last;
          final altCover = File('$_documentsDirPath/offline_covers/$relName');
          if (altCover.existsSync()) return altCover.path;
        }
      }
    }
    return null;
  }

  static List<Song> getDownloadedSongs() {
    if (!Hive.isBoxOpen(boxName)) return [];
    final List<Song> songs = [];
    for (final key in _box.keys) {
      final data = _box.get(key);
      if (data != null && data is Map) {
        final song = Song.fromMap(data);
        // Verify local file exists on disk
        final p = getLocalFilePath(song.id);
        if (p != null) {
          final cp = getLocalCoverPath(song.id) ?? song.localCoverPath;
          songs.add(song.copyWith(localFilePath: p, localCoverPath: cp));
        }
      }
    }
    songs.sort((a, b) => (b.downloadedAt ?? 0).compareTo(a.downloadedAt ?? 0));
    return songs;
  }

  // ================= Concurrency Controlled Batch Operations ================= //

  /// Checks if all songs in a given collection are downloaded
  static bool areAllDownloaded(List<Song> songs) {
    if (songs.isEmpty) return false;
    return songs.every(isSongDownloaded);
  }

  /// Counts how many songs in the list are downloaded
  static int getDownloadedCount(List<Song> songs) {
    return songs.where(isSongDownloaded).length;
  }

  /// Calculates aggregate batch progress (0.0 to 1.0)
  static double getBatchDownloadProgress(List<Song> songs) {
    if (songs.isEmpty) return 0.0;
    if (areAllDownloaded(songs)) return 1.0;

    double totalContribution = 0.0;
    final active = activeDownloads.value;

    for (final song in songs) {
      if (isSongDownloaded(song)) {
        totalContribution += 1.0;
      } else if (active.containsKey(song.id)) {
        totalContribution += active[song.id] ?? 0.0;
      }
    }

    return (totalContribution / songs.length).clamp(0.0, 1.0);
  }

  /// Returns true if any song in the given collection is currently downloading or in queue
  static bool isAnyDownloading(List<Song> songs) {
    return songs.any(isSongQueuedOrDownloading);
  }

  /// Adds a list of songs to the managed download queue (batch download)
  static Future<void> downloadBatch(List<Song> songs) async {
    for (final song in songs) {
      if (!isSongDownloaded(song) && !isSongQueuedOrDownloading(song)) {
        _downloadQueue.add(song);
      }
    }
    queueLengthNotifier.value = _downloadQueue.length;
    _processQueue();
  }

  /// Automatically downloads liked songs up to the user-configured cap when connected to Wi-Fi
  static Future<int> triggerSmartDownloads() async {
    if (!SettingsManager.isSmartDownloadsEnabled) return 0;

    final onWifi = await ConnectivityService.isWifi();
    if (!onWifi) return 0;

    final likedSongs = FavoritesManager.getFavorites();
    if (likedSongs.isEmpty) return 0;

    final cap = SettingsManager.smartDownloadsCap;
    final candidates = likedSongs.take(cap).toList();

    int queued = 0;
    for (final song in candidates) {
      if (!isSongDownloaded(song) && !isSongQueuedOrDownloading(song)) {
        _downloadQueue.add(song);
        queued++;
      }
    }
    if (queued > 0) {
      queueLengthNotifier.value = _downloadQueue.length;
      _processQueue();
      AppLogger.log('DownloadManager', 'Smart Downloads queued $queued liked songs on Wi-Fi (cap: $cap)');
    }
    return queued;
  }

  /// Cancels an active or queued download for a single song
  static void cancelDownload(String songId) {
    _downloadQueue.removeWhere((s) => s.id == songId);
    queueLengthNotifier.value = _downloadQueue.length;

    final token = _cancelTokens.remove(songId);
    if (token != null && !token.isCancelled) {
      token.cancel('Download cancelled by user');
    }

    _activeDownloadSongIds.remove(songId);

    final updated = Map<String, double>.from(activeDownloads.value);
    updated.remove(songId);
    activeDownloads.value = updated;

    _processQueue();
  }

  /// Cancels all active and queued downloads in a batch
  static void cancelBatch(List<Song> songs) {
    for (final song in songs) {
      cancelDownload(song.id);
    }
  }

  static void _updateBackgroundServiceState() {
    final activeCount = _activeDownloadSongIds.length;
    final queuedCount = _downloadQueue.length;
    final totalRemaining = activeCount + queuedCount;
    if (totalRemaining > 0) {
      unawaited(BatteryOptimizationService.startDataSync(
        title: 'Downloading Music',
        message: '$activeCount active • $queuedCount waiting in queue',
        progress: activeCount,
        max: totalRemaining,
      ));
    } else {
      unawaited(BatteryOptimizationService.stopDataSync());
    }
  }

  /// Internal queue processor enforcing maxConcurrentDownloads
  static void _processQueue() {
    _updateBackgroundServiceState();
    while (_activeDownloadSongIds.length < maxConcurrentDownloads && _downloadQueue.isNotEmpty) {
      final nextSong = _downloadQueue.removeAt(0);
      queueLengthNotifier.value = _downloadQueue.length;
      _activeDownloadSongIds.add(nextSong.id);
      _updateBackgroundServiceState();

      final cancelToken = DownloadCancelToken();
      _cancelTokens[nextSong.id] = cancelToken;

      _executeSingleDownload(nextSong, cancelToken: cancelToken).whenComplete(() {
        if (identical(_cancelTokens[nextSong.id], cancelToken)) {
          _activeDownloadSongIds.remove(nextSong.id);
          _cancelTokens.remove(nextSong.id);
        }
        _updateBackgroundServiceState();
        _processQueue(); // Automatically trigger next waiting song
      });
    }
  }

  /// Direct single-song download entrypoint (adds to queue or downloads immediately)
  static Future<bool> downloadSong(Song song, {Function(double progress)? onProgress}) async {
    if (isSongDownloaded(song)) return true;
    if (isSongQueuedOrDownloading(song)) return true;

    _downloadQueue.add(song);
    queueLengthNotifier.value = _downloadQueue.length;
    _processQueue();
    return true;
  }

  /// Low-level worker that executes the download with CancelToken and bitrate scaling
  static Future<bool> _executeSingleDownload(
    Song song, {
    Function(double progress)? onProgress,
    DownloadCancelToken? cancelToken,
  }) async {
    if (isSongDownloaded(song)) return true;

    final token = cancelToken ?? DownloadCancelToken();
    _cancelTokens[song.id] = token;

    try {
      _clearDownloadError(song.id);

      // N1: Honor "Download on Wi-Fi only" setting before starting download
      if (SettingsManager.isDownloadWifiOnlyEnabled) {
        final onWifi = await ConnectivityService.isWifi();
        if (!onWifi) {
          _recordDownloadError(
            song.id,
            AppError(
              category: AppErrorCategory.offline,
              userMessage: 'Connect to Wi-Fi to download "${song.title}" (Wi-Fi Only is enabled).',
              actionLabel: 'Retry',
              actionType: AppActionType.retry,
              errorCode: 'ERR_DOWNLOAD_WIFI_ONLY',
            ),
          );
          return false;
        }
      }

      // 1. Resolve Audio URL via unified DefaultStreamResolver for 4-stage fallback resilience
      String? audioUrl = song.streamUrl;
      if (audioUrl == null || audioUrl.isEmpty || DefaultStreamResolver.isStreamExpired(song.id)) {
        try {
          audioUrl = await DefaultStreamResolver().resolveStreamUrl(song);
        } catch (e) {
          AppLogger.log('DownloadManager', 'DefaultStreamResolver download attempt notice: $e');
        }
      }

      // Secondary fallback if StreamResolver returned null
      if (audioUrl == null || audioUrl.isEmpty) {
        if (song.source == 'youtube') {
          audioUrl = await YouTubeClient.getAudioStreamUrl(song.id);
        } else {
          final matches = await SaavnClient.search('${song.title} ${song.artist}', limit: 1);
          if (matches.isNotEmpty) {
            audioUrl = matches.first.streamUrl;
          }
        }
      }

      if (audioUrl == null || audioUrl.isEmpty) {
        final err = AppError(
          category: AppErrorCategory.songUnavailable,
          userMessage: 'Audio stream unavailable for "${song.title}".',
          actionLabel: 'Retry',
          actionType: AppActionType.retry,
          errorCode: 'ERR_DOWNLOAD_STREAM_UNAVAILABLE',
        );
        _recordDownloadError(song.id, err);
        return false;
      }
      if (token.isCancelled) return false;

      // Quality bitrate adjustments for JioSaavn download
      if (audioUrl.contains('jiosaavn') || audioUrl.contains('saavncdn.com') || audioUrl.contains('.mp4')) {
        final q = SettingsManager.downloadQuality;
        audioUrl = SaavnBitrateHelper.toBitrate(audioUrl, q);
      }

      // 2. Prepare Storage Directory (N2: honor custom download path & desktop base dir)
      final basePath = _documentsDirPath ??
          (await ((Platform.isWindows || Platform.isLinux || Platform.isMacOS)
                  ? getApplicationSupportDirectory()
                  : getApplicationDocumentsDirectory()))
              .path;
      Directory audioDir = Directory('$basePath/offline_audio');
      final customPath = SettingsManager.downloadPath.trim();
      if (customPath.isNotEmpty && customPath != 'Internal Storage') {
        final candidateDir = Directory(customPath);
        try {
          if (!candidateDir.existsSync()) {
            candidateDir.createSync(recursive: true);
          }
          audioDir = candidateDir;
        } catch (_) {
          audioDir = Directory('$basePath/offline_audio');
        }
      }
      if (!audioDir.existsSync()) {
        audioDir.createSync(recursive: true);
      }

      final safeName = song.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final lowerAudioUrl = audioUrl.toLowerCase();
      final audioExt = (lowerAudioUrl.contains('.mp4') ||
              lowerAudioUrl.contains('.m4a') ||
              lowerAudioUrl.contains('mime=audio%2fmp4') ||
              lowerAudioUrl.contains('mime=audio/mp4'))
          ? 'm4a'
          : (lowerAudioUrl.contains('.webm') ||
                  lowerAudioUrl.contains('mime=audio%2fwebm') ||
                  lowerAudioUrl.contains('mime=audio/webm'))
              ? 'webm'
              : 'mp3';
      final filePath = '${audioDir.path}/$safeName.$audioExt';
      final tempFilePath = '$filePath.download';

      // 2b. High-Res Artwork Pre-Resolution
      String targetCoverUrl = song.coverUrl;
      if (targetCoverUrl.isEmpty || CoverArtResolver.isPlaylistCover(targetCoverUrl) || targetCoverUrl.contains('unsplash.com')) {
        try {
          final resolvedArt = await CoverArtResolver.resolveCover(song);
          if (resolvedArt.isNotEmpty && !CoverArtResolver.isPlaylistCover(resolvedArt)) {
            targetCoverUrl = resolvedArt;
          }
        } catch (e) {
      AppLogger.debug('DownloadManager', 'Handled exception: $e');
    }
      }
      if (targetCoverUrl.isEmpty) {
        final catalogArt = CatalogDatabase.getSongCoverArt(song.title, artist: song.artist, album: song.album) ??
            CatalogDatabase.getMoviePoster(song.album);
        if (catalogArt != null && catalogArt.isNotEmpty) {
          targetCoverUrl = catalogArt;
        }
      }

      final coversDir = Directory('$basePath/offline_covers');
      if (!coversDir.existsSync()) {
        coversDir.createSync(recursive: true);
      }
      final coverPath = '${coversDir.path}/$safeName.jpg';
      final tempCoverPath = '$coverPath.download';

      // 3. Track active progress & expected size
      activeDownloads.value = {
        ...activeDownloads.value,
        song.id: 0.0,
      };

      final expectedClen = int.tryParse(Uri.tryParse(audioUrl)?.queryParameters['clen'] ?? '') ?? -1;
      int expectedTotalBytes = expectedClen;

      final downloadUrl = await YouTubeChunkProxy.wrapIfNeeded(audioUrl);
      final isProxied = downloadUrl != audioUrl;

      // googlevideo.com refuses downloads whose User-Agent doesn't match the
      // client that issued the URL.
      final ytDownloadHeaders = (!isProxied && YouTubeClient.isYouTubeStreamUrl(downloadUrl))
          ? (Map<String, String>.from(YouTubeClient.headersForUrl(downloadUrl))..remove('Range'))
          : null;

      String? localCoverFilePath;
      final Future<LyricsState?> lyricsFuture = (song.lyrics != null && song.lyrics!.trim().isNotEmpty)
          ? Future.value(null)
          : LyricsClient.instance
              .fetchLyrics(
                trackId: song.id,
                title: song.title,
                artist: song.artist,
                album: song.album,
                durationSeconds: song.duration,
                coverUrl: song.coverUrl,
                source: song.source,
                language: song.language ?? '',
              )
              .then<LyricsState?>((s) => s)
              .timeout(const Duration(seconds: 6), onTimeout: () => null)
              .catchError((_) => null);
      final downloadFutures = <Future<dynamic>>[
        _downloadFile(
          downloadUrl,
          tempFilePath,
          headers: ytDownloadHeaders,
          stableResumeKey:
              'song:${song.id}:${Uri.tryParse(audioUrl)?.queryParameters['itag'] ?? ''}:${Uri.tryParse(audioUrl)?.queryParameters['clen'] ?? ''}',
          cancelToken: token,
          onReceiveProgress: (received, total) {
            if (total > 0) expectedTotalBytes = total;
            if (total > 0 && !token.isCancelled) {
              final p = received / total;
              final prev = activeDownloads.value[song.id] ?? -1.0;
              if (p >= 1.0 || (p - prev).abs() >= 0.02) {
                activeDownloads.value = {
                  ...activeDownloads.value,
                  song.id: p,
                };
                onProgress?.call(p);
              }
            }
          },
        ),
      ];

      // Download high-res cover art concurrently with the audio stream
      if (targetCoverUrl.isNotEmpty && (targetCoverUrl.startsWith('http://') || targetCoverUrl.startsWith('https://'))) {
        downloadFutures.add(
          _downloadFile(
            targetCoverUrl,
            tempCoverPath,
            cancelToken: token,
          ).then((_) {
            final tempCoverFile = File(tempCoverPath);
            if (tempCoverFile.existsSync() && tempCoverFile.lengthSync() > 100) {
              final targetCover = File(coverPath);
              if (targetCover.existsSync()) targetCover.deleteSync();
              tempCoverFile.renameSync(coverPath);
              localCoverFilePath = coverPath;
            }
          }).catchError((e) {
            AppLogger.log('DownloadManager', 'Artwork download notice for "${song.title}": $e');
          }),
        );
      }

      await Future.wait(downloadFutures);

      if (token.isCancelled) {
        // Clean up partial temporary files if cancelled
        final partial = File(tempFilePath);
        if (partial.existsSync()) partial.deleteSync();
        final partialCover = File(tempCoverPath);
        if (partialCover.existsSync()) partialCover.deleteSync();
        return false;
      }

      // Download Atomic Verification: check temp file and compare with HTTP Content-Length
      final tempFile = File(tempFilePath);
      if (!tempFile.existsSync()) {
        throw AppError(
          category: AppErrorCategory.songUnavailable,
          userMessage: 'Download verification failed: File not written to storage.',
          errorCode: 'ERR_DOWNLOAD_FILE_MISSING',
        );
      }

      final downloadedBytes = tempFile.lengthSync();
      if (expectedTotalBytes > 0 && downloadedBytes < expectedTotalBytes) {
        // Do NOT delete partial file: preserve it so subsequent retries resume via HTTP Range
        throw AppError(
          category: AppErrorCategory.songUnavailable,
          userMessage: 'Download interrupted: ($downloadedBytes/$expectedTotalBytes bytes). Resumable on retry.',
          errorCode: 'ERR_DOWNLOAD_CORRUPTED',
        );
      }

      if (downloadedBytes < 1024) {
        tempFile.deleteSync();
        throw AppError(
          category: AppErrorCategory.songUnavailable,
          userMessage: 'Download verification failed: Media stream is corrupt or empty.',
          errorCode: 'ERR_DOWNLOAD_TOO_SMALL',
        );
      }

      // Atomic promotion: Replace target file only after verification succeeds
      final finalFile = File(filePath);
      if (finalFile.existsSync()) {
        finalFile.deleteSync();
      }
      tempFile.renameSync(filePath);

      // Verify or assign localCoverFilePath
      if (localCoverFilePath == null && File(coverPath).existsSync()) {
        localCoverFilePath = coverPath;
      }

      String? downloadedLyrics = song.lyrics;
      if (downloadedLyrics == null || downloadedLyrics.trim().isEmpty) {
        final lyricsState = await lyricsFuture;
        if (lyricsState?.lyrics != null && lyricsState!.lyrics!.trim().isNotEmpty) {
          downloadedLyrics = lyricsState.lyrics;
        }
      }

      // 4. Save metadata to Hive
      final downloadedSong = song.copyWith(
        coverUrl: targetCoverUrl.isNotEmpty ? targetCoverUrl : song.coverUrl,
        lyrics: downloadedLyrics,
        isDownloaded: true,
        localFilePath: filePath,
        localCoverPath: localCoverFilePath,
        downloadedAt: DateTime.now().millisecondsSinceEpoch,
        source: 'offline',
      );

      await _box.put(song.id, downloadedSong.toMap());
      _downloadBloomFilter.add(song.id);
      _clearDownloadError(song.id);
      downloadedSongsNotifier.value = getDownloadedSongs();

      // Clean up progress
      final updated = Map<String, double>.from(activeDownloads.value);
      updated.remove(song.id);
      activeDownloads.value = updated;

      return true;
    } catch (e, stack) {
      final appErr = ErrorHandler.resolve(e, stackTrace: stack, context: 'DownloadManager.downloadSong');
      _recordDownloadError(song.id, appErr);
      final updated = Map<String, double>.from(activeDownloads.value);
      updated.remove(song.id);
      activeDownloads.value = updated;
      return false;
    }
  }

  // ================= Storage Inspection & Deletion ================= //

  static Future<void> deleteSong(String songId) async {
    cancelDownload(songId);

    if (Hive.isBoxOpen(boxName)) {
      final data = _box.get(songId);
      if (data != null && data is Map) {
        final path = getLocalFilePath(songId) ?? data['localFilePath']?.toString();
        if (path != null) {
          final file = File(path);
          if (file.existsSync()) {
            file.deleteSync();
          }
        }
        final coverPath = data['localCoverPath']?.toString() ?? getLocalCoverPath(songId);
        if (coverPath != null) {
          final coverFile = File(coverPath);
          if (coverFile.existsSync()) {
            coverFile.deleteSync();
          }
        }
      }
      await _box.delete(songId);
      _rebuildBloomFilter();
    }

    downloadedSongsNotifier.value = getDownloadedSongs();
  }

  /// Deletes all downloaded songs and clears the storage box
  static Future<void> deleteAllDownloads() async {
    // Cancel all in-flight downloads
    for (final id in List<String>.from(_activeDownloadSongIds)) {
      cancelDownload(id);
    }
    _downloadQueue.clear();
    queueLengthNotifier.value = 0;

    // Delete recorded local files (including custom download paths) + default dirs
    try {
      for (final key in _box.keys) {
        final raw = _box.get(key);
        if (raw is Map) {
          for (final field in const ['localFilePath', 'localCoverPath']) {
            final p = raw[field]?.toString();
            if (p != null && p.isNotEmpty) {
              try {
                final f = File(p);
                if (f.existsSync()) f.deleteSync();
              } catch (e) {
                AppLogger.debug('DownloadManager', 'Error deleting $p: $e');
              }
            }
          }
        }
      }
      final basePath = _documentsDirPath ??
          (await ((Platform.isWindows || Platform.isLinux || Platform.isMacOS)
                  ? getApplicationSupportDirectory()
                  : getApplicationDocumentsDirectory()))
              .path;
      final audioDir = Directory('$basePath/offline_audio');
      if (audioDir.existsSync()) {
        final files = audioDir.listSync();
        for (final file in files) {
          if (file is File) {
            try {
              file.deleteSync();
            } catch (e) {
              AppLogger.log('DownloadManager', 'Error deleting offline file ${file.path}: $e');
            }
          }
        }
      }
      final coversDir = Directory('$basePath/offline_covers');
      if (coversDir.existsSync()) {
        final files = coversDir.listSync();
        for (final file in files) {
          if (file is File) {
            try {
              file.deleteSync();
            } catch (e) {
      AppLogger.debug('DownloadManager', 'Handled exception: $e');
    }
          }
        }
      }
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'DownloadManager.clearAllDownloads');
    }

    if (Hive.isBoxOpen(boxName)) {
      await _box.clear();
      _downloadBloomFilter.clear();
    }

    downloadedSongsNotifier.value = [];
  }

  /// Lazy backfill: silently downloads missing cover art for already-downloaded songs when connected
  static Future<void> backfillMissingCovers() => _backfillMissingCoversImpl();

  /// Returns file size in bytes for a specific song
  static int getSongFileSizeBytes(String songId) {
    if (!Hive.isBoxOpen(boxName)) return 0;
    final data = _box.get(songId);
    if (data != null && data is Map) {
      final path = getLocalFilePath(songId) ?? data['localFilePath']?.toString();
      if (path != null) {
        final file = File(path);
        if (file.existsSync()) {
          return file.lengthSync();
        }
      }
    }
    return 0;
  }

  /// Returns formatted file size for a specific song
  static String getSongFileSizeString(String songId) {
    final bytes = getSongFileSizeBytes(songId);
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  /// Returns total size of all offline files in bytes
  static int getTotalOfflineSizeBytes() {
    int totalBytes = 0;
    for (final song in getDownloadedSongs()) {
      if (song.localFilePath != null) {
        final f = File(song.localFilePath!);
        if (f.existsSync()) {
          totalBytes += f.lengthSync();
        }
      }
    }
    return totalBytes;
  }

  static String getFormattedTotalSize() {
    final totalBytes = getTotalOfflineSizeBytes();
    final mb = totalBytes / (1024 * 1024);
    if (mb > 1024) {
      return '${(mb / 1024).toStringAsFixed(1)} GB';
    }
    return '${mb.toStringAsFixed(1)} MB';
  }
}
