import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../models/song.dart';
import '../api_client.dart';
import '../connectivity_service.dart';

/// Stores per-query track selection counts locally in Hive for 0ms ranking boosts
/// and asynchronously syncs clicks to the backend search_click_history table.
class SearchClickFeedbackService {
  SearchClickFeedbackService._();

  static const String boxName = 'search_click_feedback';
  static Box? _box;
  static final Map<String, Map<String, int>> _memoryCounts = <String, Map<String, int>>{};

  static Future<void> init() async {
    try {
      _box ??= await Hive.openBox(boxName);
      for (final key in _box!.keys) {
        final raw = _box!.get(key);
        if (raw is Map) {
          final parsed = <String, int>{};
          raw.forEach((k, v) {
            final count = int.tryParse(v.toString());
            if (count != null && count > 0) {
              parsed[k.toString()] = count;
            }
          });
          if (parsed.isNotEmpty) {
            _memoryCounts[key.toString()] = parsed;
          }
        }
      }
    } catch (_) {}
  }

  static String _normQuery(String q) => q.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static double getClickBoost(String query, String songId) {
    final norm = _normQuery(query);
    if (norm.isEmpty || songId.isEmpty) return 0.0;
    final count = _memoryCounts[norm]?[songId] ?? 0;
    if (count <= 0) return 0.0;
    return (0.12 + 0.06 * math.log(count + 1) / math.ln10).clamp(0.0, 0.25);
  }

  static Future<void> recordSelection(String query, Song song) async {
    final norm = _normQuery(query);
    if (norm.isEmpty || song.id.isEmpty) return;

    final map = _memoryCounts.putIfAbsent(norm, () => <String, int>{});
    map[song.id] = (map[song.id] ?? 0) + 1;

    try {
      _box ??= Hive.isBoxOpen(boxName) ? Hive.box(boxName) : null;
      await _box?.put(norm, map);
    } catch (_) {}

    if (ConnectivityService.currentIsOnline) {
      unawaited(_syncToBackend(norm, song));
    }
  }

  static Future<void> _syncToBackend(String normQuery, Song song) async {
    try {
      await ApiClient.recordSearchClick(song);
    } catch (e) {
      debugPrint('[SearchClickFeedbackService] backend sync notice: $e');
    }
  }

  @visibleForTesting
  static void clearForTest() {
    _memoryCounts.clear();
  }
}
