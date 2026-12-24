import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../domain/models/track_entity.dart';
import '../../domain/models/song.dart';
import '../auth/supabase_service.dart';
import '../platform/app_logger.dart';

/// Unified Favorites Manager for Paatu Paadava.
/// Supports zero-latency local Hive operations with bi-directional Supabase cloud sync (`liked_songs`).
class FavoritesManager {
  static const String boxName = 'favorite_songs';
  static final ValueNotifier<List<Song>> favoritesNotifier = ValueNotifier<List<Song>>([]);
  static const Uuid _uuid = Uuid();
  static bool _isSyncing = false;

  static Future<void> init() async {
    await Hive.openBox(boxName);
    _refreshList();
  }

  static Box get _box => Hive.box(boxName);

  static void _refreshList() {
    final List<Song> list = [];
    for (final key in _box.keys) {
      final data = _box.get(key);
      if (data != null && data is Map) {
        try {
          list.add(Song.fromMap(data));
        } catch (e) {
          AppLogger.log('FavoritesManager', 'Corrupt favorite item ignored: $e');
        }
      }
    }
    favoritesNotifier.value = list;
  }

  static bool isFavorite(String songId) {
    if (!Hive.isBoxOpen(boxName)) {
      return favoritesNotifier.value.any((s) => s.id == songId);
    }
    return _box.containsKey(songId);
  }

  static Future<bool> toggleFavorite(Song song) async {
    if (isFavorite(song.id)) {
      await _box.delete(song.id);
      _refreshList();
      _deleteFavoriteFromCloud(song.id);
      return false;
    } else {
      await _box.put(song.id, song.toMap());
      _refreshList();
      _pushFavoriteToCloud(song);
      return true;
    }
  }

  static List<Song> getFavorites() {
    return List.from(favoritesNotifier.value);
  }

  /// Asynchronously push a favorite addition to Supabase
  static void _pushFavoriteToCloud(Song song) {
    final supaUser = SupabaseService.currentUser;
    final client = SupabaseService.client;
    if (supaUser == null || client == null) return;

    Future(() async {
      try {
        await client.from('liked_songs').upsert({
          'id': _uuid.v4(),
          'user_id': supaUser.id,
          'track_id': song.id,
          'title': TrackEntity.sanitize(song.title),
          'artist': TrackEntity.sanitize(song.artist),
          'cover_url': song.coverUrl,
          'audio_url': song.streamUrl,
          'language': song.language ?? '',
        }, onConflict: 'user_id, track_id');
      } catch (e) {
        debugPrint('[FavoritesManager] Cloud favorite push notice: $e');
      }
    });
  }

  static const String _pendingDeleteKey = 'pending_deleted_favorites';

  static List<String> _getPendingDeletes() {
    if (!Hive.isBoxOpen('settings')) return const [];
    final raw = Hive.box('settings').get(_pendingDeleteKey);
    return (raw is List) ? raw.map((e) => e.toString()).toList() : const [];
  }

  static Future<void> _setPendingDeletes(List<String> ids) async {
    if (!Hive.isBoxOpen('settings')) return;
    await Hive.box('settings').put(_pendingDeleteKey, ids);
  }

  /// Asynchronously delete a favorite from Supabase (with persistent tombstone retry)
  static void _deleteFavoriteFromCloud(String songId) {
    final pending = _getPendingDeletes().toSet()..add(songId);
    unawaited(_setPendingDeletes(pending.toList()).catchError((Object e) {
      AppLogger.debug('FavoritesManager', 'Pending delete persist notice: $e');
    }));

    final supaUser = SupabaseService.currentUser;
    final client = SupabaseService.client;
    if (supaUser == null || client == null) return;

    Future(() async {
      try {
        await client
            .from('liked_songs')
            .delete()
            .eq('user_id', supaUser.id)
            .eq('track_id', songId);
        final remaining = _getPendingDeletes()..remove(songId);
        await _setPendingDeletes(remaining);
      } catch (e) {
        debugPrint('[FavoritesManager] Cloud favorite delete notice: $e');
      }
    });
  }

  /// Bi-directional synchronization with Supabase `liked_songs`:
  /// - Flushes pending offline deletions first.
  /// - Downloads remote favorites not present in local Hive.
  /// - Uploads local favorites created while offline to Supabase.
  static Future<void> syncWithCloud() async {
    if (_isSyncing) return;
    final supaUser = SupabaseService.currentUser;
    final client = SupabaseService.client;
    if (supaUser == null || client == null) return;

    _isSyncing = true;
    try {
      final pendingDeletes = _getPendingDeletes();
      if (pendingDeletes.isNotEmpty) {
        final stillPending = <String>[];
        for (final trackId in pendingDeletes) {
          try {
            await client
                .from('liked_songs')
                .delete()
                .eq('user_id', supaUser.id)
                .eq('track_id', trackId)
                .timeout(const Duration(seconds: 5));
          } catch (_) {
            stillPending.add(trackId);
          }
        }
        await _setPendingDeletes(stillPending);
      }
      final blockedIds = _getPendingDeletes().toSet();

      // 1. Fetch remote favorites
      final List<dynamic> remoteData = await client
          .from('liked_songs')
          .select('id, track_id, title, artist, cover_url, audio_url, language')
          .eq('user_id', supaUser.id)
          .timeout(const Duration(seconds: 5));

      final Set<String> remoteTrackIds = {};

      for (final item in remoteData) {
        final trackId = (item['track_id'] ?? item['yt_video_id'])?.toString() ?? '';
        if (trackId.isEmpty || blockedIds.contains(trackId)) continue;
        remoteTrackIds.add(trackId);

        if (!_box.containsKey(trackId)) {
          final song = Song(
            id: trackId,
            title: TrackEntity.sanitize(item['title'], fallback: 'Unknown Song'),
            artist: TrackEntity.sanitize(item['artist'], fallback: 'Various Artists'),
            album: '',
            duration: 0,
            coverUrl: item['cover_url']?.toString() ?? '',
            streamUrl: item['audio_url']?.toString(),
            language: item['language']?.toString(),
          );
          await _box.put(trackId, song.toMap());
        }
      }

      // 2. Upload any local offline favorites to remote via single batch upsert
      final List<Song> localFavorites = getFavorites();
      final List<Map<String, dynamic>> toUpsert = [];
      for (final local in localFavorites) {
        if (!remoteTrackIds.contains(local.id)) {
          toUpsert.add({
            'id': _uuid.v4(),
            'user_id': supaUser.id,
            'track_id': local.id,
            'title': TrackEntity.sanitize(local.title),
            'artist': TrackEntity.sanitize(local.artist),
            'cover_url': local.coverUrl,
            'audio_url': local.streamUrl,
            'language': local.language ?? '',
          });
        }
      }

      if (toUpsert.isNotEmpty) {
        try {
          await client
              .from('liked_songs')
              .upsert(toUpsert, onConflict: 'user_id, track_id')
              .timeout(const Duration(seconds: 5));
        } catch (e) {
          debugPrint('[FavoritesManager] Batch local favorite cloud sync notice: $e');
        }
      }

      _refreshList();
      debugPrint('[FavoritesManager] Synced ${remoteTrackIds.length} remote and ${localFavorites.length} local favorites.');
    } catch (e) {
      debugPrint('[FavoritesManager] Sync error: $e');
    } finally {
      _isSyncing = false;
    }
  }
}
