import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../domain/models/song.dart';
import '../../domain/models/lyrics_state.dart';
import '../../logic/stream_resolver.dart';
import '../network/lyrics_client.dart';
import '../platform/app_logger.dart';
import '../youtube/youtube_chunk_proxy.dart';
import 'download_manager.dart';
import '../network/connectivity_service.dart';
import 'settings_manager.dart';

/// Spotify & Apple Music style Predictive Smart Caching Service.
/// Automatically pre-downloads upcoming tracks in the active queue and radio buffer
/// into an LRU-managed local cache so playback never stalls when mobile data drops.
class SmartCacheService {
  SmartCacheService._();
  static final SmartCacheService instance = SmartCacheService._();

  static int get maxCacheBytes {
    final configuredBytes = SettingsManager.maxCacheSizeMb * 1024 * 1024;
    return (configuredBytes ~/ 2).clamp(50 * 1024 * 1024, 1024 * 1024 * 1024);
  }
  static const int minValidAudioSizeBytes = 100 * 1024; // 100 KB sanity minimum

  static const String _purgeFlagKey = 'smart_cache_v3_verified_purged';

  static final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 15);

  Future<int> _downloadFile(String url, String savePath, {Map<String, String>? headers}) async {
    final uri = Uri.parse(url);
    final request = await _httpClient.getUrl(uri);
    headers?.forEach((k, v) => request.headers.set(k, v));
    final response = await request.close();
    if (response.statusCode >= 400) {
      throw HttpException('Pre-cache download failed with status ${response.statusCode}', uri: uri);
    }
    final expectedBytes = response.contentLength;
    final file = File(savePath);
    final sink = file.openWrite();
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 25))) { sink.add(chunk); }
      await sink.flush();
    } finally {
      await sink.close();
    }
    return expectedBytes;
  }

  final Map<String, File> _cachedAudioMap = {};
  final Map<String, int> _cacheSizeBytes = {};
  final Map<String, int> _expectedSizeBytes = {};
  final Map<String, DateTime> _cacheLastAccessed = {};
  int _totalCacheBytes = 0;
  final Set<String> _activeDownloadingSongIds = {};
  Directory? _smartCacheDir;
  bool _isInitialized = false;
  Timer? _stabilityTimer;
  int _queueGeneration = 0;

  /// In-memory reactive counter of cached songs for UI/diagnostic visibility
  final ValueNotifier<int> cachedSongsCountNotifier = ValueNotifier<int>(0);

  /// Initializes SmartCacheService and indexes existing cached files
  Future<void> init() async {
    if (_isInitialized) return;
    try {
      final baseDir = await getTemporaryDirectory();
      _smartCacheDir = Directory('${baseDir.path}/smart_cache');
      if (!await _smartCacheDir!.exists()) {
        await _smartCacheDir!.create(recursive: true);
      }
      await _purgeLegacyUnverifiedCacheOnce();
      await _indexCachedFiles();
      _isInitialized = true;
      AppLogger.log('SmartCacheService', 'Initialized with ${_cachedAudioMap.length} pre-cached songs');
    } catch (e) {
      AppLogger.debug('SmartCacheService', 'Initialization notice: $e');
    }
  }

  /// Scans smart_cache directory and populates index asynchronously
  Future<void> _indexCachedFiles() async {
    if (_smartCacheDir == null || !await _smartCacheDir!.exists()) return;
    _cachedAudioMap.clear();
    _cacheSizeBytes.clear();
    _cacheLastAccessed.clear();
    _totalCacheBytes = 0;

    try {
      await for (final entity in _smartCacheDir!.list()) {
        if (entity is File && !entity.path.endsWith('.tmp') && !entity.path.endsWith('.size')) {
          final stat = await entity.stat();
          if (stat.size >= minValidAudioSizeBytes) {
            final fileName = entity.uri.pathSegments.last;
            final songId = _decodeSongIdFromFileName(fileName);
            if (songId.isNotEmpty) {
              final expected = _readExpectedSizeSidecar(entity.path);
              if (expected > 0 && stat.size != expected) {
                try {
                  await entity.delete();
                } catch (_) {}
                continue;
              }
              _cachedAudioMap[songId] = entity;
              _cacheSizeBytes[songId] = stat.size;
              if (expected > 0) _expectedSizeBytes[songId] = expected;
              _cacheLastAccessed[songId] = stat.modified;
              _totalCacheBytes += stat.size;
            }
          }
        }
      }
      cachedSongsCountNotifier.value = _cachedAudioMap.length;
    } catch (e) {
      AppLogger.log('SmartCacheService', 'Error indexing cache files: $e');
    }
  }

  String _encodeFileName(String songId) {
    final sanitized = songId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return 'cache_$sanitized.mp4';
  }

  String _decodeSongIdFromFileName(String fileName) {
    if (fileName.startsWith('cache_') && fileName.endsWith('.mp4')) {
      return fileName.substring(6, fileName.length - 4);
    }
    return '';
  }

  /// Returns true if the song is ready in offline smart cache
  bool isCached(String songId) {
    final sanitized = songId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return _cachedAudioMap.containsKey(sanitized);
  }

  /// Returns true if a background download is currently in flight for [songId]
  bool isDownloading(String songId) {
    final sanitized = songId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return _activeDownloadingSongIds.contains(sanitized);
  }

  /// Returns the cached audio File if available and complete, otherwise null.
  File? getCachedAudioFile(String songId) {
    final sanitized = songId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final file = _cachedAudioMap[sanitized];
    if (file != null) {
      if (!isCacheFileComplete(songId, file)) {
        _evictCorruptEntry(sanitized, file);
        return null;
      }
      _cacheLastAccessed[sanitized] = DateTime.now();
      return file;
    }
    return null;
  }

  /// Verifies that [file] exists, meets the minimum size, and matches any recorded expected byte length.
  bool isCacheFileComplete(String songId, File file) {
    if (!file.existsSync()) return false;
    final actual = file.lengthSync();
    if (actual < minValidAudioSizeBytes) return false;
    final sanitized = songId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final expected = _expectedSizeBytes[sanitized] ?? _readExpectedSizeSidecar(file.path);
    if (expected > 0 && actual != expected) return false;
    return true;
  }

  Future<void> _purgeLegacyUnverifiedCacheOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_purgeFlagKey) == true) return;
      await clearCache();
      await prefs.setBool(_purgeFlagKey, true);
      AppLogger.log('SmartCacheService', 'Purged legacy unverified smart_cache files on upgrade');
    } catch (e) {
      AppLogger.debug('SmartCacheService', 'Legacy cache purge notice: $e');
    }
  }

  int _readExpectedSizeSidecar(String audioPath) {
    try {
      final sidecar = File('$audioPath.size');
      return sidecar.existsSync() ? (int.tryParse(sidecar.readAsStringSync().trim()) ?? -1) : -1;
    } catch (_) {
      return -1;
    }
  }

  void _evictCorruptEntry(String sanitizedId, File file) {
    final size = _cacheSizeBytes.remove(sanitizedId) ?? 0;
    _cachedAudioMap.remove(sanitizedId);
    _expectedSizeBytes.remove(sanitizedId);
    _cacheLastAccessed.remove(sanitizedId);
    _totalCacheBytes = (_totalCacheBytes - size).clamp(0, maxCacheBytes * 2);
    cachedSongsCountNotifier.value = _cachedAudioMap.length;
    try {
      if (file.existsSync()) file.deleteSync();
      final sidecar = File('${file.path}.size');
      if (sidecar.existsSync()) sidecar.deleteSync();
    } catch (e) {
      AppLogger.debug('SmartCacheService', 'Corrupt entry cleanup notice: $e');
    }
  }

  /// Triggered whenever the active track or queue updates:
  /// Holds predictive caching for 12s until the current song is stable, then caches [preloadCount] (default 1) track.
  void onQueueUpdated(Song? activeSong, List<Song> upcomingQueue, {int preloadCount = 1}) {
    _stabilityTimer?.cancel();
    final gen = ++_queueGeneration;
    if (upcomingQueue.isEmpty) return;

    _stabilityTimer = Timer(const Duration(seconds: 12), () {
      unawaited(() async {
        try {
          if (!ConnectivityService.currentIsOnline) return;
          if (DefaultStreamResolver.isResolving) {
            await DefaultStreamResolver.waitForIdleResolution(
              maxWait: const Duration(seconds: 4),
            );
          }
          if (gen != _queueGeneration) return;
          if (SettingsManager.smartCacheWifiOnlyNotifier.value) {
            final isWifi = await ConnectivityService.isWifi();
            if (!isWifi) return;
          }
          if (!_isInitialized) await init();

          int activeIdx = 0;
          if (activeSong != null) {
            final idx = upcomingQueue.indexWhere((s) => s.id == activeSong.id);
            if (idx != -1) activeIdx = idx;
          }
          final candidates = upcomingQueue.skip(activeIdx + 1).take(preloadCount).toList();
          for (final song in candidates) {
            if (DownloadManager.isDownloaded(song.id) || isCached(song.id)) continue;
            await _cacheTrack(song);
          }
          await _enforceLruCap();
        } catch (e) {
          AppLogger.log('SmartCacheService', 'Queue predictive pre-caching notice: $e');
        }
      }());
    });
  }

  /// Downloads and caches a single song (audio + lyrics) predictively
  Future<void> _cacheTrack(Song song) async {
    final sanitizedId = song.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    if (_activeDownloadingSongIds.contains(sanitizedId)) return;
    _activeDownloadingSongIds.add(sanitizedId);

    if (_smartCacheDir == null) {
      _activeDownloadingSongIds.remove(sanitizedId);
      return;
    }

    try {
      // Pre-fetch lyrics simultaneously in background
      unawaited(LyricsClient.instance.fetchLyrics(
        trackId: song.id, title: song.title, artist: song.artist, album: song.album,
        durationSeconds: song.duration, coverUrl: song.coverUrl, source: song.source,
        language: song.language ?? '',
      ).catchError((_) => const LyricsState.idle()));

      // Resolve stream URL
      String? streamUrl = song.streamUrl;
      if (streamUrl == null || streamUrl.isEmpty || DefaultStreamResolver.isStreamExpired(song.id)) {
        streamUrl = await DefaultStreamResolver().resolveStreamUrl(song);
      }

      if (streamUrl == null || streamUrl.isEmpty) {
        _activeDownloadingSongIds.remove(sanitizedId);
        return;
      }

      final fileName = _encodeFileName(song.id);
      final targetFile = File('${_smartCacheDir!.path}/$fileName');
      final tmpFile = File('${_smartCacheDir!.path}/$fileName.tmp');

      if (targetFile.existsSync() && isCacheFileComplete(song.id, targetFile)) {
        _cachedAudioMap[sanitizedId] = targetFile;
        return;
      }

      AppLogger.log('SmartCacheService', 'Predictive caching started for: "${song.title}"');

      final expectedClen = int.tryParse(Uri.tryParse(streamUrl)?.queryParameters['clen'] ?? '') ?? -1;
      final downloadUrl = await YouTubeChunkProxy.wrapIfNeeded(streamUrl);
      final isProxied = downloadUrl != streamUrl;
      final isGoogleVideo = downloadUrl.contains('googlevideo.com');
      final headers = (!isProxied && isGoogleVideo) ? DefaultStreamResolver.streamingHeaders : null;

      final responseLength = await _downloadFile(downloadUrl, tmpFile.path, headers: headers);
      final expectedSize = expectedClen > 0 ? expectedClen : responseLength;

      if (await tmpFile.exists()) {
        final length = await tmpFile.length();
        final sizeMatches = expectedSize <= 0 || length == expectedSize;
        if (length >= minValidAudioSizeBytes && sizeMatches) {
          if (await targetFile.exists()) await targetFile.delete();
          await tmpFile.rename(targetFile.path);
          if (expectedSize > 0) {
            try {
              await File('${targetFile.path}.size').writeAsString('$expectedSize');
            } catch (e) {
              AppLogger.debug('SmartCacheService', 'Size sidecar write notice: $e');
            }
            _expectedSizeBytes[sanitizedId] = expectedSize;
          }
          _cachedAudioMap[sanitizedId] = targetFile;
          _cacheSizeBytes[sanitizedId] = length;
          _cacheLastAccessed[sanitizedId] = DateTime.now();
          _totalCacheBytes += length;
          cachedSongsCountNotifier.value = _cachedAudioMap.length;
          AppLogger.log('SmartCacheService', 'Predictive caching complete for: "${song.title}" (${(length / (1024 * 1024)).toStringAsFixed(1)} MB)');
        } else {
          AppLogger.log('SmartCacheService', 'Discarding incomplete pre-cache for "${song.title}" ($length/$expectedSize bytes)');
          await tmpFile.delete();
        }
      }
    } catch (e) {
      AppLogger.log('SmartCacheService', 'Error pre-caching track "${song.title}": $e');
    } finally {
      _activeDownloadingSongIds.remove(sanitizedId);
    }
  }

  /// Enforces LRU size cap (150 MB) using in-memory index
  Future<void> _enforceLruCap() async {
    if (_totalCacheBytes <= maxCacheBytes) return;

    try {
      final entries = _cacheLastAccessed.entries.toList();
      entries.sort((a, b) => a.value.compareTo(b.value));

      int evicted = 0;
      final targetBytes = (maxCacheBytes * 0.75).round();

      for (final entry in entries) {
        if (_totalCacheBytes <= targetBytes) break;
        final songId = entry.key;
        if (_activeDownloadingSongIds.contains(songId)) continue;

        final file = _cachedAudioMap[songId];
        final size = _cacheSizeBytes[songId] ?? 0;

        try {
          if (file != null) {
            if (await file.exists()) await file.delete();
            final sidecar = File('${file.path}.size');
            if (await sidecar.exists()) await sidecar.delete();
          }
          _cachedAudioMap.remove(songId);
          _cacheSizeBytes.remove(songId);
          _expectedSizeBytes.remove(songId);
          _cacheLastAccessed.remove(songId);
          _totalCacheBytes -= size;
          evicted++;
        } catch (e) { AppLogger.debug('SmartCacheService', 'Handled exception: $e'); }
      }

      cachedSongsCountNotifier.value = _cachedAudioMap.length;
      if (evicted > 0) {
        AppLogger.log('SmartCacheService', 'LRU cache eviction: purged $evicted old tracks, new cache size: ${(_totalCacheBytes / (1024 * 1024)).toStringAsFixed(1)} MB');
      }
    } catch (e) {
      AppLogger.log('SmartCacheService', 'LRU enforcement notice: $e');
    }
  }

  /// Clears entire smart cache folder
  Future<void> clearCache() async {
    if (_smartCacheDir == null || !await _smartCacheDir!.exists()) return;
    try {
      await for (final entity in _smartCacheDir!.list()) {
        if (entity is File) {
          try { await entity.delete(); } catch (e) { AppLogger.debug('SmartCacheService', 'Handled exception: $e'); }
        }
      }
      _cachedAudioMap.clear();
      _cacheSizeBytes.clear();
      _expectedSizeBytes.clear();
      _cacheLastAccessed.clear();
      _totalCacheBytes = 0;
      cachedSongsCountNotifier.value = 0;
      AppLogger.log('SmartCacheService', 'Smart cache cleared');
    } catch (e) {
      AppLogger.log('SmartCacheService', 'clearCache notice: $e');
    }
  }
}
