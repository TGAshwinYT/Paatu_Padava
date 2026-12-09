import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../../domain/models/song.dart';
import '../../domain/models/lyrics_state.dart';
import '../../logic/stream_resolver.dart';
import '../network/lyrics_client.dart';
import '../platform/app_logger.dart';
import 'download_manager.dart';
import '../network/connectivity_service.dart';
import 'settings_manager.dart';

/// Spotify & Apple Music style Predictive Smart Caching Service.
/// Automatically pre-downloads upcoming tracks in the active queue and radio buffer
/// into an LRU-managed local cache so playback never stalls when mobile data drops.
class SmartCacheService {
  SmartCacheService._();
  static final SmartCacheService instance = SmartCacheService._();

  static const int maxCacheBytes = 150 * 1024 * 1024; // 150 MB smart cache cap (~30 tracks)
  static const int minValidAudioSizeBytes = 100 * 1024; // 100 KB sanity minimum

  static final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 15);

  Future<void> _downloadFile(String url, String savePath, {Map<String, String>? headers}) async {
    final uri = Uri.parse(url);
    final request = await _httpClient.getUrl(uri);
    headers?.forEach((k, v) => request.headers.set(k, v));
    final response = await request.close();
    if (response.statusCode >= 400) {
      throw HttpException('Pre-cache download failed with status ${response.statusCode}', uri: uri);
    }
    final file = File(savePath);
    final sink = file.openWrite();
    try {
      await response.pipe(sink);
    } finally {
      await sink.close();
    }
  }

  final Map<String, File> _cachedAudioMap = {};
  final Map<String, int> _cacheSizeBytes = {};
  final Map<String, DateTime> _cacheLastAccessed = {};
  int _totalCacheBytes = 0;
  final Set<String> _activeDownloadingSongIds = {};
  Directory? _smartCacheDir;
  bool _isInitialized = false;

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
        if (entity is File && !entity.path.endsWith('.tmp')) {
          final stat = await entity.stat();
          if (stat.size >= minValidAudioSizeBytes) {
            final fileName = entity.uri.pathSegments.last;
            final songId = _decodeSongIdFromFileName(fileName);
            if (songId.isNotEmpty) {
              _cachedAudioMap[songId] = entity;
              _cacheSizeBytes[songId] = stat.size;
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

  /// Returns the cached audio File if available, otherwise null
  File? getCachedAudioFile(String songId) {
    final sanitized = songId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final file = _cachedAudioMap[sanitized];
    if (file != null) {
      _cacheLastAccessed[sanitized] = DateTime.now();
      return file;
    }
    return null;
  }

  /// Triggered whenever the active track or queue updates:
  /// Identifies the next [preloadCount] upcoming tracks (default 2) and caches them predictively in the background.
  void onQueueUpdated(Song? activeSong, List<Song> upcomingQueue, {int preloadCount = 2}) {
    if (upcomingQueue.isEmpty) return;

    // Run in unawaited background task so player audio thread is never impeded
    unawaited(() async {
      try {
        if (!ConnectivityService.currentIsOnline) return;

        // Respect Download Over Wi-Fi Only setting to prevent unmetered cellular data drain
        if (SettingsManager.downloadWifiOnlyNotifier.value) {
          final isWifi = await ConnectivityService.isWifi();
          if (!isWifi) return;
        }

        if (!_isInitialized) await init();

        // Find active index
        int activeIdx = 0;
        if (activeSong != null) {
          final idx = upcomingQueue.indexWhere((s) => s.id == activeSong.id);
          if (idx != -1) activeIdx = idx;
        }

        // Slice next track (default 1)
        final candidates = upcomingQueue
            .skip(activeIdx + 1)
            .take(preloadCount)
            .toList();

        for (final song in candidates) {
          // If already manually downloaded or already in smart cache, skip
          if (DownloadManager.isDownloaded(song.id) || isCached(song.id)) {
            continue;
          }
          await _cacheTrack(song);
        }

        // Run LRU eviction after caching
        await _enforceLruCap();
      } catch (e) {
        AppLogger.log('SmartCacheService', 'Queue predictive pre-caching notice: $e');
      }
    }());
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
        trackId: song.id,
        title: song.title,
        artist: song.artist,
        durationSeconds: song.duration,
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

      if (targetFile.existsSync() && targetFile.lengthSync() >= minValidAudioSizeBytes) {
        _cachedAudioMap[sanitizedId] = targetFile;
        _activeDownloadingSongIds.remove(sanitizedId);
        return;
      }

      AppLogger.log('SmartCacheService', 'Predictive caching started for: "${song.title}"');

      final isGoogleVideo = streamUrl.contains('googlevideo.com');
      final headers = isGoogleVideo ? DefaultStreamResolver.streamingHeaders : null;

      await _downloadFile(
        streamUrl,
        tmpFile.path,
        headers: headers,
      );

      if (await tmpFile.exists()) {
        final length = await tmpFile.length();
        if (length >= minValidAudioSizeBytes) {
          if (await targetFile.exists()) await targetFile.delete();
          await tmpFile.rename(targetFile.path);
          _cachedAudioMap[sanitizedId] = targetFile;
          _cacheSizeBytes[sanitizedId] = length;
          _cacheLastAccessed[sanitizedId] = DateTime.now();
          _totalCacheBytes += length;
          cachedSongsCountNotifier.value = _cachedAudioMap.length;
          AppLogger.log('SmartCacheService', 'Predictive caching complete for: "${song.title}" (${(length / (1024 * 1024)).toStringAsFixed(1)} MB)');
        } else {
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
          if (file != null && await file.exists()) {
            await file.delete();
          }
          _cachedAudioMap.remove(songId);
          _cacheSizeBytes.remove(songId);
          _cacheLastAccessed.remove(songId);
          _totalCacheBytes -= size;
          evicted++;
        } catch (e) {
      AppLogger.debug('SmartCacheService', 'Handled exception: $e');
    }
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
          try {
            await entity.delete();
          } catch (e) {
      AppLogger.debug('SmartCacheService', 'Handled exception: $e');
    }
        }
      }
      _cachedAudioMap.clear();
      _cacheSizeBytes.clear();
      _cacheLastAccessed.clear();
      _totalCacheBytes = 0;
      cachedSongsCountNotifier.value = 0;
      AppLogger.log('SmartCacheService', 'Smart cache cleared');
    } catch (e) {
      AppLogger.log('SmartCacheService', 'clearCache notice: $e');
    }
  }
}
