import 'package:hive_flutter/hive_flutter.dart';
import '../../domain/models/song.dart';
import '../platform/app_logger.dart';

/// Persists the last played queue, track index, and playback position in Hive
/// so the mini-player restores paused on app reopen without eagerly resolving
/// expired stream URLs.
class PlaybackPersistenceService {
  PlaybackPersistenceService._();
  static const String _boxName = 'playback_state';

  static Future<Box> _box() async =>
      Hive.isBoxOpen(_boxName) ? Hive.box(_boxName) : await Hive.openBox(_boxName);

  static Future<void> saveState({
    required List<Song> queue,
    required int index,
    required int positionMs,
    bool shuffleEnabled = false,
    String repeatMode = 'off',
  }) async {
    if (queue.isEmpty) return;
    try {
      final box = await _box();
      final safeIndex = index.clamp(0, queue.length - 1);
      final start = (safeIndex - 20).clamp(0, queue.length);
      final end = (start + 50).clamp(0, queue.length);
      final slice = queue.sublist(start, end);
      final adjustedIndex = (safeIndex - start).clamp(0, slice.length - 1);
      await box.put('last_session', {
        'queue': slice.map((s) {
          final m = s.toMap();
          m.remove('streamUrl');
          m.remove('stream_url');
          return m;
        }).toList(),
        'index': adjustedIndex,
        'position_ms': positionMs < 0 ? 0 : positionMs,
        'shuffle_enabled': shuffleEnabled,
        'repeat_mode': repeatMode,
      });
    } catch (e) {
      AppLogger.debug('PlaybackPersistenceService', 'saveState notice: $e');
    }
  }

  static Future<({List<Song> queue, int index, Duration position, bool shuffleEnabled, String repeatMode})?> loadState() async {
    try {
      final box = await _box();
      final data = box.get('last_session');
      if (data is! Map) return null;
      final rawQueue = data['queue'] as List?;
      if (rawQueue == null || rawQueue.isEmpty) return null;
      final queue = rawQueue
          .whereType<Map>()
          .map((m) => Song.fromMap(Map<String, dynamic>.from(m)))
          .toList();
      if (queue.isEmpty) return null;
      final idx = ((data['index'] as num?)?.toInt() ?? 0).clamp(0, queue.length - 1);
      final posMs = (data['position_ms'] as num?)?.toInt() ?? 0;
      final shuffleEnabled = data['shuffle_enabled'] == true;
      final repeatMode = data['repeat_mode']?.toString() ?? 'off';
      return (
        queue: queue,
        index: idx,
        position: Duration(milliseconds: posMs),
        shuffleEnabled: shuffleEnabled,
        repeatMode: repeatMode,
      );
    } catch (e) {
      AppLogger.debug('PlaybackPersistenceService', 'loadState notice: $e');
      return null;
    }
  }
}
