import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../domain/models/song.dart';
import '../network/api_client.dart';
import '../network/connectivity_service.dart';

/// Stores per-query track selection counts and timestamps locally in Hive for 0ms ranking boosts
/// with 14-day exponential decay, and asynchronously syncs query->song clicks to the backend.
class SearchClickFeedbackService {
  SearchClickFeedbackService._();

  static const String boxName = 'search_click_feedback';
  static const double halfLifeDays = 14.0;
  static Box? _box;
  static final Map<String, Map<String, ({int count, int lastTapMs})>> _memoryCounts =
      <String, Map<String, ({int count, int lastTapMs})>>{};

  static Future<void> init() async {
    try {
      _box ??= await Hive.openBox(boxName);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (final key in _box!.keys) {
        final raw = _box!.get(key);
        if (raw is Map) {
          final parsed = <String, ({int count, int lastTapMs})>{};
          raw.forEach((k, v) {
            if (v is Map) {
              final count = int.tryParse(v['count']?.toString() ?? '');
              final ts = int.tryParse(v['ts']?.toString() ?? '') ?? nowMs;
              if (count != null && count > 0) {
                parsed[k.toString()] = (count: count, lastTapMs: ts);
              }
            } else {
              final count = int.tryParse(v.toString());
              if (count != null && count > 0) {
                parsed[k.toString()] = (count: count, lastTapMs: nowMs);
              }
            }
          });
          if (parsed.isNotEmpty) {
            _memoryCounts[key.toString()] = parsed;
          }
        }
      }
    } catch (e) {
      debugPrint('[SearchClickFeedbackService] load from Hive failed: $e');
    }
  }

  static String _normQuery(String q) => q.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static double getClickBoost(String query, String songId, {int? nowEpochMs}) {
    final norm = _normQuery(query);
    if (norm.isEmpty || songId.isEmpty) return 0.0;
    final entry = _memoryCounts[norm]?[songId];
    if (entry == null || entry.count <= 0) return 0.0;

    final nowMs = nowEpochMs ?? DateTime.now().millisecondsSinceEpoch;
    final ageDays = math.max(0.0, (nowMs - entry.lastTapMs) / 86400000.0);
    final decay = math.pow(0.5, ageDays / halfLifeDays).toDouble();

    // Small signal on 1st tap (0.03) so accidental clicks don't dominate; grows on repeat picks.
    final rawBoost = entry.count == 1
        ? 0.03
        : (0.08 + 0.08 * math.log(entry.count) / math.ln10).clamp(0.0, 0.25);
    return (rawBoost * decay).clamp(0.0, 0.25);
  }

  static Future<void> recordSelection(String query, Song song, {int? nowEpochMs}) async {
    final norm = _normQuery(query);
    if (norm.isEmpty || song.id.isEmpty) return;

    final nowMs = nowEpochMs ?? DateTime.now().millisecondsSinceEpoch;
    final map = _memoryCounts.putIfAbsent(norm, () => <String, ({int count, int lastTapMs})>{});
    final prev = map[song.id];
    map[song.id] = (count: (prev?.count ?? 0) + 1, lastTapMs: nowMs);

    try {
      _box ??= Hive.isBoxOpen(boxName) ? Hive.box(boxName) : null;
      final serialized = map.map((k, v) => MapEntry(k, {'count': v.count, 'ts': v.lastTapMs}));
      await _box?.put(norm, serialized);
    } catch (e) {
      debugPrint('[SearchClickFeedbackService] persist to Hive failed: $e');
    }

    if (ConnectivityService.currentIsOnline) {
      unawaited(_syncToBackend(norm, song));
    }
  }

  static Future<void> _syncToBackend(String normQuery, Song song) async {
    try {
      await ApiClient.recordSearchClick(song, query: normQuery);
    } catch (e) {
      debugPrint('[SearchClickFeedbackService] backend sync notice: $e');
    }
  }

  @visibleForTesting
  static void clearForTest() {
    _memoryCounts.clear();
  }
}
