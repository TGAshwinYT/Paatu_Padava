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
  static const int maxQueries = 200;
  static Box? _box;
  static final Map<String, Map<String, ({int count, int lastTapMs, String title})>> _memoryCounts =
      <String, Map<String, ({int count, int lastTapMs, String title})>>{};

  static Future<void> init() async {
    try {
      _box ??= await Hive.openBox(boxName);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (final key in _box!.keys) {
        final raw = _box!.get(key);
        if (raw is Map) {
          final parsed = <String, ({int count, int lastTapMs, String title})>{};
          raw.forEach((k, v) {
            if (v is Map) {
              final count = int.tryParse(v['count']?.toString() ?? '');
              final ts = int.tryParse(v['ts']?.toString() ?? '') ?? nowMs;
              final title = v['title']?.toString() ?? '';
              if (count != null && count > 0) {
                parsed[k.toString()] = (count: count, lastTapMs: ts, title: title);
              }
            } else {
              final count = int.tryParse(v.toString());
              if (count != null && count > 0) {
                parsed[k.toString()] = (count: count, lastTapMs: nowMs, title: '');
              }
            }
          });
          if (parsed.isNotEmpty) {
            _memoryCounts[key.toString()] = parsed;
          }
        }
      }
      while (_memoryCounts.length > maxQueries) {
        final evictedKey = _memoryCounts.keys.first;
        _memoryCounts.remove(evictedKey);
        try {
          await _box?.delete(evictedKey);
        } catch (e) {
          debugPrint('[SearchClickFeedbackService] Hive trim delete failed for "$evictedKey": $e');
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
    final queryMap = _memoryCounts[norm];
    final entry = queryMap?[songId];
    if (entry == null || entry.count <= 0) return 0.0;
    // Touch key for true LRU recency ordering
    _memoryCounts.remove(norm);
    _memoryCounts[norm] = queryMap!;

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
    String? evictedKey;
    Map<String, ({int count, int lastTapMs, String title})>? evictedValue;
    final existingMap = _memoryCounts.remove(norm);
    if (existingMap == null && _memoryCounts.length >= maxQueries) {
      evictedKey = _memoryCounts.keys.first;
      evictedValue = _memoryCounts.remove(evictedKey);
    }
    final map = existingMap ?? <String, ({int count, int lastTapMs, String title})>{};
    final prev = map[song.id];
    map[song.id] = (
      count: (prev?.count ?? 0) + 1,
      lastTapMs: nowMs,
      title: song.title.trim().isNotEmpty ? song.title.trim() : (prev?.title ?? ''),
    );
    _memoryCounts[norm] = map;

    _box ??= Hive.isBoxOpen(boxName) ? Hive.box(boxName) : null;
    try {
      final serialized = map.map(
        (k, v) => MapEntry(k, {'count': v.count, 'ts': v.lastTapMs, 'title': v.title}),
      );
      await _box?.put(norm, serialized);
      if (evictedKey != null) {
        await _box?.delete(evictedKey);
      }
    } catch (e) {
      // Roll back in-memory state so memory and Hive stay consistent
      if (prev != null) {
        map[song.id] = prev;
      } else {
        map.remove(song.id);
      }
      if (existingMap == null && map.isEmpty) {
        _memoryCounts.remove(norm);
      }
      if (evictedKey != null && evictedValue != null) {
        _memoryCounts[evictedKey] = evictedValue;
      }
      debugPrint('[SearchClickFeedbackService] persist to Hive failed: $e');
      rethrow;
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

  /// Returns the most-tapped canonical track title previously chosen for [query],
  /// enabling 0ms query-rewrite fast paths (e.g. "punjiri" -> "Punchiri").
  static String? getLearnedTitle(String query) {
    final norm = _normQuery(query);
    if (norm.isEmpty) return null;
    final map = _memoryCounts[norm];
    if (map == null || map.isEmpty) return null;

    String? bestTitle;
    int bestCount = 0;
    for (final entry in map.values) {
      if (entry.title.isNotEmpty && entry.count > bestCount) {
        bestCount = entry.count;
        bestTitle = entry.title;
      }
    }
    return bestTitle;
  }

  @visibleForTesting
  static void clearForTest() {
    _memoryCounts.clear();
  }
}
