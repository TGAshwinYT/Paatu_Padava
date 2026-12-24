import 'dart:async';
import 'package:hive_flutter/hive_flutter.dart';
import '../platform/app_logger.dart';

/// Persisted bounded cache of YouTube video IDs confirmed permanently unplayable
/// (deleted, private, copyright-removed, geo-blocked, or members-only).
///
/// Entries expire after [ttl] (7 days) so tracks that return later are retried.
/// Safe to use before Hive is opened (gracefully falls back to in-memory map).
class UnplayableTrackStore {
  static const String boxName = 'unplayable_tracks_box';
  static const Duration ttl = Duration(days: 7);
  static const int maxEntries = 300;

  static final Map<String, ({String reason, int tsMs})> _memCache = {};
  static Box? _box;
  static bool _isInitializing = false;

  static Future<void> init() async {
    if (_box != null && _box!.isOpen) return;
    if (_isInitializing) return;
    _isInitializing = true;
    try {
      _box = Hive.isBoxOpen(boxName)
          ? Hive.box(boxName)
          : await Hive.openBox(boxName);
      final now = DateTime.now().millisecondsSinceEpoch;
      final expiredKeys = <dynamic>[];
      for (final key in _box!.keys) {
        final raw = _box!.get(key);
        if (raw is Map) {
          final ts = (raw['ts'] as num?)?.toInt() ?? 0;
          final reason = raw['reason']?.toString() ?? 'Unavailable';
          if (ts > 0 && (now - ts) < ttl.inMilliseconds) {
            _memCache[key.toString()] = (reason: reason, tsMs: ts);
          } else {
            expiredKeys.add(key);
          }
        } else {
          expiredKeys.add(key);
        }
      }
      for (final k in expiredKeys) {
        await _box!.delete(k);
      }
      if (_memCache.isNotEmpty) {
        AppLogger.log(
          'UnplayableTrackStore',
          'Hydrated ${_memCache.length} unplayable YouTube IDs (pruned ${expiredKeys.length} expired).',
        );
      }
    } catch (e) {
      AppLogger.debug('UnplayableTrackStore', 'Init notice (using in-memory only): $e');
    } finally {
      _isInitializing = false;
    }
  }

  static void _ensureLazyOpen() {
    if (_box != null && _box!.isOpen) return;
    if (Hive.isBoxOpen(boxName)) {
      _box = Hive.box(boxName);
    }
  }

  static void markUnplayable(String videoId, String reason) {
    final cleanId = videoId.trim();
    if (cleanId.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = _memCache[cleanId];
    if (existing != null && (now - existing.tsMs) < ttl.inMilliseconds) return;

    if (_memCache.length >= maxEntries) {
      final oldestKey = _memCache.keys.first;
      _memCache.remove(oldestKey);
      _ensureLazyOpen();
      if (_box != null && _box!.isOpen) {
        unawaited(_box!.delete(oldestKey).catchError((Object e) {
          AppLogger.debug('UnplayableTrackStore', 'Evict delete notice: $e');
        }));
      }
    }

    _memCache[cleanId] = (reason: reason, tsMs: now);
    _ensureLazyOpen();
    if (_box != null && _box!.isOpen) {
      unawaited(_box!.put(cleanId, {'reason': reason, 'ts': now}).catchError((Object e) {
        AppLogger.debug('UnplayableTrackStore', 'Persist notice: $e');
      }));
    }
  }

  static bool isUnplayable(String videoId) {
    final cleanId = videoId.trim();
    if (cleanId.isEmpty) return false;
    final entry = _memCache[cleanId];
    if (entry == null) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    if ((now - entry.tsMs) >= ttl.inMilliseconds) {
      _memCache.remove(cleanId);
      _ensureLazyOpen();
      if (_box != null && _box!.isOpen) {
        unawaited(_box!.delete(cleanId).catchError((Object e) {
          AppLogger.debug('UnplayableTrackStore', 'Expiry delete notice: $e');
        }));
      }
      return false;
    }
    return true;
  }

  static String? reason(String videoId) {
    if (!isUnplayable(videoId)) return null;
    return _memCache[videoId.trim()]?.reason;
  }

  static void clear(String videoId) {
    final cleanId = videoId.trim();
    _memCache.remove(cleanId);
    _ensureLazyOpen();
    if (_box != null && _box!.isOpen) {
      unawaited(_box!.delete(cleanId).catchError((Object e) {
        AppLogger.debug('UnplayableTrackStore', 'Clear delete notice: $e');
      }));
    }
  }

  static Future<void> clearAll() async {
    _memCache.clear();
    _ensureLazyOpen();
    if (_box != null && _box!.isOpen) {
      await _box!.clear();
    }
  }
}
