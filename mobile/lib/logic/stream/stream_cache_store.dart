import 'dart:async';
import 'package:hive/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/dsa/lru_cache.dart';
import '../../services/platform/app_logger.dart';
import '../../services/youtube_client.dart';

/// Representation of an in-memory cached stream URL with a strict Time-To-Live (TTL).
class StreamCacheEntry {
  final String url;
  final DateTime expiresAt;
  final String source;

  StreamCacheEntry(this.url, this.expiresAt, {this.source = 'unknown'});

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

/// Manages persistent Hive stream-ID mappings, O(1) LRU URL cache, and trace diagnostics.
class StreamCacheStore {
  static const Duration cacheTtl = Duration(hours: 3);
  static const String _mappingBoxName = 'resolved_stream_mappings';
  static const String _mappingPurgeFlagKey = 'resolved_stream_mappings_v2_purged';
  static Box? _mappingBox;

  static final LruCache<String, StreamCacheEntry> _streamCache =
      LruCache<String, StreamCacheEntry>(capacity: 250, defaultTtl: cacheTtl);
  static final Set<String> _invalidatedSongIds = {};
  static final Set<String> _deletedMappingIds = {};
  static final Map<String, Future<String?>> inFlightResolutions = {};
  static const int _maxTraces = 250;
  static final Map<String, String> _streamTraces = <String, String>{};
  static int _globalGeneration = 0;
  static final Map<String, int> _songGenerations = {};

  static (int, int) captureGeneration(String songId) =>
      (_globalGeneration, _songGenerations[songId] ?? 0);

  static Box? get _syncMappingBox {
    try {
      if (_mappingBox != null && _mappingBox!.isOpen) return _mappingBox;
      if (Hive.isBoxOpen(_mappingBoxName)) {
        _mappingBox = Hive.box(_mappingBoxName);
        return _mappingBox;
      }
    } catch (e) {
      AppLogger.debug('StreamResolver', 'Handled exception: $e');
    }
    return null;
  }

  static Future<bool> init() async {
    try {
      if (!Hive.isBoxOpen(_mappingBoxName)) {
        _mappingBox = await Hive.openBox(_mappingBoxName);
      } else {
        _mappingBox = Hive.box(_mappingBoxName);
      }
      await _purgeLegacyMappingsOnce();
      return true;
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'StreamCacheStore.init');
      return false;
    }
  }

  static Future<void> _purgeLegacyMappingsOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_mappingPurgeFlagKey) == true) return;
      await _mappingBox?.clear();
      _deletedMappingIds.clear();
      await prefs.setBool(_mappingPurgeFlagKey, true);
      AppLogger.log('StreamResolver', 'Purged legacy resolved_stream_mappings on upgrade');
    } catch (e) {
      AppLogger.debug('StreamResolver', 'Legacy mapping purge notice: $e');
    }
  }

  static String? getResolvedMapping(String songId) {
    if (_deletedMappingIds.contains(songId)) return null;
    try {
      final box = _syncMappingBox;
      if (box != null && box.isOpen) {
        final val = box.get(songId);
        if (val is String && val.isNotEmpty) return val;
      }
    } catch (e) {
      AppLogger.debug('StreamResolver', 'Handled exception: $e');
    }
    return null;
  }

  static void saveResolvedMapping(String songId, String mapping) {
    _deletedMappingIds.remove(songId);
    try {
      final box = _syncMappingBox;
      if (box != null && box.isOpen) {
        unawaited(
          box.put(songId, mapping).catchError((Object e, StackTrace st) {
            AppLogger.recordError(e, st, context: 'StreamCacheStore.saveResolvedMapping($songId)');
          }),
        );
      }
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'StreamCacheStore.saveResolvedMapping($songId)');
    }
  }

  static void deleteResolvedMapping(String songId) {
    _deletedMappingIds.add(songId);
    try {
      final box = _syncMappingBox;
      if (box != null && box.isOpen) {
        unawaited(
          box.delete(songId).catchError((Object e, StackTrace st) {
            AppLogger.recordError(e, st, context: 'StreamCacheStore.deleteResolvedMapping($songId)');
          }),
        );
      }
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'StreamCacheStore.deleteResolvedMapping($songId)');
    }
  }

  static void _setTrace(String songId, String trace) {
    if (_streamTraces.length >= _maxTraces && !_streamTraces.containsKey(songId)) {
      _streamTraces.remove(_streamTraces.keys.first);
    }
    _streamTraces[songId] = trace;
  }

  static void cacheStream(
    String songId,
    String url, {
    Duration ttl = cacheTtl,
    String source = 'unknown',
    int? expectedGlobalGen,
    int? expectedSongGen,
  }) {
    if (expectedGlobalGen != null && expectedGlobalGen != _globalGeneration) return;
    if (expectedSongGen != null && expectedSongGen != (_songGenerations[songId] ?? 0)) return;
    _setTrace(songId, 'cached:$source');
    _invalidatedSongIds.remove(songId);
    _streamCache.put(
      songId,
      StreamCacheEntry(url, DateTime.now().add(ttl), source: source),
      ttl: ttl,
    );
  }

  static String? getLastTrace(String songId) => _streamTraces[songId];

  static void recordTrace(String songId, String trace) {
    _setTrace(songId, trace);
    AppLogger.log('StreamTrace', '[$songId] $trace');
  }

  static String? getCachedStream(String songId) {
    if (_invalidatedSongIds.contains(songId)) return null;
    final entry = _streamCache.get(songId);
    if (entry != null) {
      if (YouTubeClient.isLinkExpired(entry.url)) {
        _streamCache.remove(songId);
        return null;
      }
      return entry.url;
    }
    return null;
  }

  static void invalidateStream(String songId) {
    _songGenerations[songId] = (_songGenerations[songId] ?? 0) + 1;
    _streamCache.remove(songId);
    inFlightResolutions.remove(songId);
    _invalidatedSongIds.add(songId);
    final mapping = getResolvedMapping(songId);
    if (mapping != null && mapping.startsWith('youtube:')) {
      final mappedYtId = mapping.substring('youtube:'.length).trim();
      if (mappedYtId.isNotEmpty && mappedYtId != songId) {
        YouTubeClient.invalidateStream(mappedYtId);
      }
    }
    YouTubeClient.invalidateStream(songId);
  }

  static void clearCache() {
    _globalGeneration++;
    _streamCache.clear();
    inFlightResolutions.clear();
    _invalidatedSongIds.clear();
  }

  static bool isStreamExpired(String songId) {
    if (_invalidatedSongIds.contains(songId)) return true;
    return _streamCache.isExpired(songId);
  }
}
