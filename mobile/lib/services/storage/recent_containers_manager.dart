import 'dart:async';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../domain/models/home_feed_models.dart';
import '../../domain/models/song.dart';
import '../platform/app_logger.dart';

/// Spotify-Style Bounded MRU/LRU Recently Played Containers Manager.
/// Tracks up to 6 recently played containers (Albums, Playlists, Daily Mixes, Liked Songs).
/// Dynamically grows from 1 to 6 items, hoists existing containers to [0][0],
/// and evicts the oldest [3][2] container upon capacity overflow.
class RecentContainersManager {
  static const String boxName = 'recent_containers_box';
  static const int maxCapacity = 6;

  static List<HomeQuickTile> _getDefaultSeeds() {
    return const [
      HomeQuickTile(
        id: 'liked_songs',
        title: 'Liked Songs',
        type: 'liked',
        coverUrl: '',
        gradient: [Color(0xFF4C1D95), Color(0xFF7C3AED)],
        tracks: [],
      ),
      HomeQuickTile(
        id: 'history',
        title: 'Recently Played',
        type: 'history',
        coverUrl: '',
        gradient: [Color(0xFF0F766E), Color(0xFF06B6D4)],
        tracks: [],
      ),
      HomeQuickTile(
        id: 'mix_1',
        title: 'Daily Mix 1',
        type: 'mix',
        coverUrl: '',
        gradient: [Color(0xFFBE185D), Color(0xFFF43F5E)],
        tracks: [],
      ),
      HomeQuickTile(
        id: 'mix_2',
        title: 'Daily Mix 2',
        type: 'mix',
        coverUrl: '',
        gradient: [Color(0xFF854D0E), Color(0xFFEAB308)],
        tracks: [],
      ),
      HomeQuickTile(
        id: 'top_10_charts',
        title: 'Top 10 Charts',
        type: 'playlist',
        coverUrl: '',
        gradient: [Color(0xFF1E3A8A), Color(0xFF3B82F6)],
        tracks: [],
      ),
      HomeQuickTile(
        id: 'mix_3',
        title: 'Daily Mix 3',
        type: 'mix',
        coverUrl: '',
        gradient: [Color(0xFF14532D), Color(0xFF22C55E)],
        tracks: [],
      ),
    ];
  }

  static final ValueNotifier<List<HomeQuickTile>> containersNotifier =
      ValueNotifier<List<HomeQuickTile>>(_getDefaultSeeds());

  static Future<void> init() async {
    try {
      if (!Hive.isBoxOpen(boxName)) {
        await Hive.openBox(boxName);
      }
      _loadFromBox();
    } catch (e) {
      AppLogger.log('RecentContainersManager', 'Hive init notice: $e');
      if (containersNotifier.value.isEmpty) {
        containersNotifier.value = List.unmodifiable(_getDefaultSeeds());
      }
    }
  }

  static void _loadFromBox() {
    try {
      if (!Hive.isBoxOpen(boxName)) return;
      final box = Hive.box(boxName);
      final rawList = box.get('recent_containers');
      if (rawList is List && rawList.isNotEmpty) {
        final List<HomeQuickTile> loaded = [];
        for (final item in rawList) {
          if (item is Map) {
            try {
              loaded.add(HomeQuickTile.fromMap(Map<String, dynamic>.from(item)));
            } catch (e) {
      AppLogger.debug('RecentContainersManager', 'Handled exception: $e');
    }
          }
        }
        if (loaded.isNotEmpty) {
          containersNotifier.value = List.unmodifiable(loaded.take(maxCapacity));
          return;
        }
      }
      // If box is empty or first run, seed default containers and persist
      final defaultSeeds = _getDefaultSeeds();
      containersNotifier.value = List.unmodifiable(defaultSeeds);
      unawaited(_persist());
    } catch (e) {
      AppLogger.log('RecentContainersManager', 'Load notice: $e');
      if (containersNotifier.value.isEmpty) {
        containersNotifier.value = List.unmodifiable(_getDefaultSeeds());
      }
    }
  }

  static Future<void> _persist() async {
    try {
      if (!Hive.isBoxOpen(boxName)) return;
      final box = Hive.box(boxName);
      final list = containersNotifier.value.map((t) => t.toMap()).toList();
      await box.put('recent_containers', list);
    } catch (e) {
      AppLogger.log('RecentContainersManager', 'Persist notice: $e');
    }
  }

  /// Records a container when user plays a track from an Album, Playlist, Mix, or Liked Songs.
  /// Hoists to [0][0] if already present, or inserts at [0][0] and evicts [3][2] if full.
  static Future<void> recordContainer({
    required String id,
    required String title,
    String? subtitle,
    required String coverUrl,
    required String type,
    List<Color> gradient = const [Color(0xFF4C1D95), Color(0xFF7C3AED)],
    List<Song> tracks = const [],
  }) async {
    final current = List<HomeQuickTile>.from(containersNotifier.value);

    // Preserve existing tracks/metadata if caller didn't supply them (e.g. PlaybackContext)
    HomeQuickTile? existing;
    final existingIdx = current.indexWhere((tile) => tile.id == id);
    if (existingIdx != -1) {
      existing = current.removeAt(existingIdx);
    }

    final resolvedTracks = tracks.isNotEmpty ? tracks : (existing?.tracks ?? const <Song>[]);
    final resolvedCover = coverUrl.isNotEmpty ? coverUrl : (existing?.coverUrl ?? '');
    final resolvedSubtitle = (subtitle != null && subtitle.isNotEmpty) ? subtitle : existing?.subtitle;

    // Create the tile
    final newTile = HomeQuickTile(
      id: id,
      title: title,
      subtitle: resolvedSubtitle,
      coverUrl: resolvedCover,
      gradient: gradient,
      tracks: resolvedTracks,
      type: type,
    );

    // Insert at [0][0]
    current.insert(0, newTile);

    // Enforce maxCapacity 6: drop [3][2] (the 6th item) if capacity exceeded
    if (current.length > maxCapacity) {
      current.removeRange(maxCapacity, current.length);
    }

    containersNotifier.value = List.unmodifiable(current);
    await _persist();
  }

  /// Hydrates any cached or default-seeded Daily Mix tiles with live tracks & covers.
  static Future<void> hydrateMixContainers(List<DailyMix> dailyMixes) async {
    if (dailyMixes.isEmpty) return;
    final current = List<HomeQuickTile>.from(containersNotifier.value);
    bool changed = false;

    for (int i = 0; i < current.length; i++) {
      final tile = current[i];
      if (tile.type != 'mix') continue;

      final mixIndex = int.tryParse(tile.id.replaceAll(RegExp(r'[^0-9]'), ''));
      DailyMix? matched;
      if (mixIndex != null) {
        matched = dailyMixes.where((m) => m.index == mixIndex).firstOrNull;
      }
      matched ??= dailyMixes
          .where((m) => m.title.toLowerCase() == tile.title.toLowerCase())
          .firstOrNull;

      if (matched == null || matched.tracks.isEmpty) continue;

      final needsUpdate = tile.tracks.isEmpty ||
          tile.coverUrl != matched.coverUrl ||
          tile.subtitle != matched.subtitle ||
          tile.tracks.length != matched.tracks.length ||
          tile.tracks.first.id != matched.tracks.first.id;

      if (needsUpdate) {
        current[i] = HomeQuickTile(
          id: tile.id,
          title: matched.title,
          subtitle: matched.subtitle,
          coverUrl: matched.coverUrl.isNotEmpty ? matched.coverUrl : tile.coverUrl,
          gradient: tile.gradient,
          tracks: matched.tracks,
          type: 'mix',
        );
        changed = true;
      }
    }

    if (changed) {
      containersNotifier.value = List.unmodifiable(current);
      await _persist();
    }
  }

  /// Clears all recent containers (e.g. for testing or user profile reset)
  static Future<void> clearAll() async {
    containersNotifier.value = List.unmodifiable(_getDefaultSeeds());
    try {
      if (Hive.isBoxOpen(boxName)) {
        await Hive.box(boxName).delete('recent_containers');
      }
    } catch (e) {
      AppLogger.debug('RecentContainersManager', 'Handled exception: $e');
    }
  }
}
