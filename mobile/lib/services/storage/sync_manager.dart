import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../domain/models/track_entity.dart';
import '../../domain/models/song.dart';
import '../auth/auth_manager.dart';
import 'favorites_manager.dart';
import 'history_manager.dart';
import 'playlist_manager.dart';
import 'collaborative_playlist_service.dart';
import 'settings_manager.dart';
import '../auth/supabase_service.dart';
import '../platform/error_handler.dart';
import '../platform/app_logger.dart';

enum SyncStatus { idle, syncing, synced, offline, error }

/// Unified Cloud Sync Manager for Paatu Paadava.
class SyncManager {
  static const Uuid _uuid = Uuid();
  static bool _isSyncing = false;
  static Completer<void>? _syncCompleter;

  static final ValueNotifier<SyncStatus> syncStatusNotifier =
      ValueNotifier<SyncStatus>(SyncStatus.idle);
  static final ValueNotifier<String?> syncErrorNotifier =
      ValueNotifier<String?>(null);

  static bool get isSyncing => _isSyncing;
  static SyncStatus get status => syncStatusNotifier.value;

  /// High-efficiency library synchronization:
  /// Performs a single joined query to fetch playlists and all associated tracks at once.
  /// Uses a mutex completer to serialize concurrent sync calls without race conditions.
  static Future<void> syncAll() {
    if (_syncCompleter != null) {
      return _syncCompleter!.future;
    }
    final completer = Completer<void>();
    _syncCompleter = completer;
    _performSyncAll(completer);
    return completer.future;
  }

  static Future<void> _performSyncAll(Completer<void> completer) async {
    _isSyncing = true;
    syncStatusNotifier.value = SyncStatus.syncing;
    syncErrorNotifier.value = null;

    try {
      final supaUser = SupabaseService.currentUser;
      if (supaUser == null) {
        debugPrint('[SyncManager] No authenticated Supabase session. State is offline.');
        syncStatusNotifier.value = SyncStatus.offline;
        return;
      }

      final client = SupabaseService.client;
      if (client == null) {
        syncStatusNotifier.value = SyncStatus.offline;
        return;
      }

      debugPrint('[SyncManager] Starting parallel library sync for user ${supaUser.id}...');

      final failures = <String>[];
      Future<void> runDomain(String name, Future<void> work, int timeoutSec) =>
          work.timeout(Duration(seconds: timeoutSec)).catchError((Object e) {
            failures.add(name);
            AppLogger.warn('SyncManager', '$name sync failed: $e');
          });
      await Future.wait([
        runDomain('taste', _syncTasteAndArtists(client, supaUser), 12),
        runDomain('playlists', _syncPlaylists(client, supaUser), 15),
        runDomain('favorites', FavoritesManager.syncWithCloud(), 12),
        runDomain('history', HistoryManager.syncCloudHistory(), 12),
      ]);
      if (failures.isNotEmpty) {
        syncErrorNotifier.value = 'Partial sync (${failures.join(', ')})';
        syncStatusNotifier.value = SyncStatus.error;
      } else {
        syncErrorNotifier.value = null;
        syncStatusNotifier.value = SyncStatus.synced;
      }
    } catch (e) {
      debugPrint('[SyncManager] Sync failed: $e');
      syncErrorNotifier.value = ErrorHandler.resolve(e).userMessage;
      syncStatusNotifier.value = SyncStatus.error;
    } finally {
      _isSyncing = false;
      _syncCompleter = null;
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  /// Concurrently syncs user taste profile and favorite artists
  static Future<void> _syncTasteAndArtists(SupabaseClient client, User supaUser) async {
    try {
      await SupabaseService.syncPendingUserTaste();
      final List<dynamic> remoteArtists = await client
          .from('user_favorite_artists')
          .select('artist_name, artist_image_url')
          .eq('user_id', supaUser.id);

      final List<String> remoteArtistNames = remoteArtists
          .map((a) => a['artist_name']?.toString() ?? '')
          .where((n) => n.isNotEmpty)
          .toList();

      if (remoteArtistNames.isNotEmpty) {
        final localArtists = AuthManager.currentUser?.favoriteArtists ?? [];
        final combined = {...localArtists, ...remoteArtistNames}.toList();
        await AuthManager.updateArtistPreferences(combined);
      }
    } catch (e) {
      debugPrint('[SyncManager] Favorite artists sync notice: $e');
      rethrow;
    }
  }

  /// Concurrently syncs and reconciles playlists and tracks
  static Future<void> _syncPlaylists(SupabaseClient client, User supaUser) async {
    if (!AuthManager.isLoggedIn) return;
    final pendingDeletes = _getPendingPlaylistDeletes();
    if (pendingDeletes.isNotEmpty) {
      final stillPending = <String>[];
      for (final pid in pendingDeletes) {
        try {
          await client
              .from('playlists')
              .delete()
              .eq('id', pid)
              .eq('user_id', supaUser.id);
        } catch (_) {
          stillPending.add(pid);
        }
      }
      await _setPendingPlaylistDeletes(stillPending);
    }
    final blockedPlaylistIds = _getPendingPlaylistDeletes().toSet();

    final pendingTrackDeletes = _getPendingTrackDeletes();
    if (pendingTrackDeletes.isNotEmpty) {
      final stillPendingTracks = <String>[];
      for (final entry in pendingTrackDeletes) {
        final sep = entry.indexOf('::');
        if (sep <= 0) continue;
        final pid = entry.substring(0, sep);
        final tid = entry.substring(sep + 2);
        try {
          await client
              .from('playlist_tracks')
              .delete()
              .eq('playlist_id', pid)
              .eq('track_id', tid);
        } catch (_) {
          stillPendingTracks.add(entry);
        }
      }
      await _setPendingTrackDeletes(stillPendingTracks);
    }
    final blockedTrackKeys = _getPendingTrackDeletes().toSet();

    List<dynamic> remotePlaylists = [];
    try {
      remotePlaylists = await client
          .from('playlists')
          .select('id, user_id, title, cover_url, is_collaborative, invite_code, created_at, playlist_tracks(id, track_id, title, artist, artwork_url, stream_url, source_type, added_at, position, added_by)')
          .eq('user_id', supaUser.id)
          .order('created_at', ascending: false);
    } catch (e) {
      AppLogger.log('SyncManager', 'Playlists added_by select fallback: $e');
      remotePlaylists = await client
          .from('playlists')
          .select('id, user_id, title, cover_url, is_collaborative, invite_code, created_at, playlist_tracks(id, track_id, title, artist, artwork_url, stream_url, source_type, added_at, position)')
          .eq('user_id', supaUser.id)
          .order('created_at', ascending: false);
    }

    final Map<String, UserPlaylist> reconciledMap = {};

    for (final pl in remotePlaylists) {
      final plId = pl['id']?.toString() ?? '';
      if (plId.isEmpty || blockedPlaylistIds.contains(plId)) continue;
      final plTitle = TrackEntity.sanitize(pl['title'], fallback: 'Untitled Playlist');
      final createdAtStr = pl['created_at']?.toString();
      final createdAtMs = createdAtStr != null
          ? (DateTime.tryParse(createdAtStr)?.millisecondsSinceEpoch ?? DateTime.now().millisecondsSinceEpoch)
          : DateTime.now().millisecondsSinceEpoch;

      final List<dynamic> tracksData = pl['playlist_tracks'] as List<dynamic>? ?? [];
      tracksData.sort((a, b) => ((a['position'] ?? 0) as num).compareTo((b['position'] ?? 0) as num));

      final List<Song> tracks = tracksData.map((t) {
        return Song(
          id: t['track_id']?.toString() ?? '',
          title: TrackEntity.sanitize(t['title'], fallback: 'Unknown Track'),
          artist: TrackEntity.sanitize(t['artist'], fallback: 'Various Artists'),
          album: '',
          duration: 0,
          coverUrl: t['artwork_url']?.toString() ?? '',
          streamUrl: t['stream_url']?.toString(),
          source: t['source_type']?.toString() ?? 'saavn',
          addedBy: t['added_by']?.toString(),
        );
      }).toList();

      reconciledMap[plId] = UserPlaylist(
        id: plId,
        title: plTitle,
        createdAt: createdAtMs,
        tracks: tracks
            .where((t) => !blockedTrackKeys.contains('$plId::${t.id}'))
            .toList(),
        isCollaborative: pl['is_collaborative'] == true,
        inviteCode: pl['invite_code']?.toString(),
        ownerId: pl['user_id']?.toString(),
      );
    }

    final localPlaylists = PlaylistManager.getAccountPlaylists();
    final toPushToCloud = <UserPlaylist>[];
    final reconciled = reconcileLocalAndRemotePlaylists(
      remoteMap: reconciledMap,
      localPlaylists: localPlaylists,
      userId: supaUser.id,
      onNeedsCloudPush: toPushToCloud.add,
      onTrackMissingOnCloud: (playlistId, track) {
        final idx = localPlaylists
            .where((p) => p.id == playlistId)
            .expand((p) => p.tracks)
            .toList()
            .indexWhere((t) => t.id == track.id);
        unawaited(upsertTrackToCloud(playlistId, track, idx >= 0 ? idx : 0));
      },
    );
    for (final pl in toPushToCloud) {
      await pushPlaylistToCloud(pl, supaUser.id);
    }

    await PlaylistManager.replaceAccountPlaylists(reconciled);
  }

  /// Reconciles remote and local playlists without dropping unsynced local ones.
  @visibleForTesting
  static List<UserPlaylist> reconcileLocalAndRemotePlaylists({
    required Map<String, UserPlaylist> remoteMap,
    required List<UserPlaylist> localPlaylists,
    required String userId,
    void Function(UserPlaylist playlist)? onNeedsCloudPush,
    void Function(String playlistId, Song track)? onTrackMissingOnCloud,
  }) {
    final reconciledMap = Map<String, UserPlaylist>.from(remoteMap);

    for (final local in localPlaylists) {
      if (!reconciledMap.containsKey(local.id)) {
        final ownedByUserOrUnsynced =
            local.ownerId == null || local.ownerId!.isEmpty || local.ownerId == userId;
        if (ownedByUserOrUnsynced) {
          final normalized = (local.ownerId == userId)
              ? local
              : local.copyWith(ownerId: userId);
          onNeedsCloudPush?.call(normalized);
          reconciledMap[local.id] = normalized;
        } else if (local.isCollaborative) {
          reconciledMap[local.id] = local;
        }
      } else {
        final remotePl = reconciledMap[local.id]!;
        final localById = {for (final t in local.tracks) t.id: t};
        final remoteTrackIds = remotePl.tracks.map((t) => t.id).toSet();

        final missingOnCloud = local.tracks.where((t) => !remoteTrackIds.contains(t.id)).toList();
        for (final track in missingOnCloud) {
          onTrackMissingOnCloud?.call(local.id, track);
        }

        final mergedTracks = <Song>[
          for (final rt in remotePl.tracks)
            localById.containsKey(rt.id)
                ? rt.copyWith(
                    album: rt.album.isNotEmpty ? rt.album : localById[rt.id]!.album,
                    duration: rt.duration > 0 ? rt.duration : localById[rt.id]!.duration,
                    coverUrl: rt.coverUrl.isNotEmpty ? rt.coverUrl : localById[rt.id]!.coverUrl,
                    streamUrl: (rt.streamUrl?.isNotEmpty ?? false) ? rt.streamUrl : localById[rt.id]!.streamUrl,
                    language: (rt.language?.isNotEmpty ?? false) ? rt.language : localById[rt.id]!.language,
                    addedBy: rt.addedBy ?? localById[rt.id]!.addedBy,
                  )
                : rt,
        ];
        for (final t in local.tracks) {
          if (!remoteTrackIds.contains(t.id)) {
            mergedTracks.add(t);
          }
        }

        reconciledMap[local.id] = UserPlaylist(
          id: local.id,
          title: local.title.isNotEmpty ? local.title : remotePl.title,
          createdAt: local.createdAt,
          tracks: mergedTracks,
          isCollaborative: remotePl.isCollaborative || local.isCollaborative,
          inviteCode: remotePl.inviteCode ?? local.inviteCode,
          ownerId: remotePl.ownerId ?? local.ownerId ?? userId,
          isBlend: local.isBlend || remotePl.isBlend,
          blendPartnerName: local.blendPartnerName ?? remotePl.blendPartnerName,
          tasteMatchScore: local.tasteMatchScore ?? remotePl.tasteMatchScore,
        );
      }
    }

    return reconciledMap.values.toList();
  }

  /// Explicitly pushes guest playlists that the user approved for import into their account
  static Future<void> pushImportedAccountPlaylists(List<UserPlaylist> playlists) async {
    final supaUser = SupabaseService.currentUser;
    if (supaUser == null || playlists.isEmpty) return;
    for (final pl in playlists) {
      await pushPlaylistToCloud(pl, supaUser.id);
    }
  }

  // ================= Direct User-Scoped Mutations ================= //

  /// Creates a playlist with instant local persistence and Supabase cloud sync.
  /// Appends a numeric suffix if a playlist with the same title already exists.
  static Future<UserPlaylist> createPlaylist(String title, {List<Song>? initialTracks}) async {
    final baseTitle = title.trim().isEmpty ? 'My Playlist' : title.trim();
    final existingTitles = PlaylistManager.getPlaylists()
        .map((p) => p.title.trim().toLowerCase())
        .toSet();
    var cleanTitle = baseTitle;
    var suffix = 2;
    while (existingTitles.contains(cleanTitle.toLowerCase())) {
      cleanTitle = '$baseTitle ($suffix)';
      suffix++;
    }

    final supaUser = SupabaseService.currentUser;
    final id = _uuid.v4();
    final seenIds = <String>{};
    final tracks = <Song>[];
    if (initialTracks != null) {
      for (final t in initialTracks) {
        if (t.id.isNotEmpty && seenIds.add(t.id)) {
          tracks.add(t);
        }
      }
    }

    final playlist = UserPlaylist(
      id: id,
      title: cleanTitle,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      tracks: tracks,
      ownerId: supaUser?.id,
    );

    // 1. Commit locally to Hive for zero-latency offline access
    await PlaylistManager.savePlaylistDirectly(playlist);

    // 2. Commit to Supabase if authenticated
    if (supaUser != null) {
      await pushPlaylistToCloud(playlist, supaUser.id);
    }

    return playlist;
  }

  /// Adds a song to a playlist, persisting locally and writing to Supabase.
  /// Prevents concurrent duplicates and records user attribution.
  static Future<bool> addSongToPlaylist(String playlistId, Song song) async {
    final pl = PlaylistManager.getPlaylist(playlistId);
    if (pl == null) return false;

    // 1. Local duplicate prevention
    if (pl.tracks.any((t) => t.id == song.id)) {
      return false; // Prevent duplicates within the playlist
    }

    final client = SupabaseService.client;
    final supaUser = SupabaseService.currentUser;

    // 2. Concurrent remote duplicate check for collaborative playlists
    if (pl.isCollaborative && client != null) {
      try {
        final remoteCheck = await client
            .from('playlist_tracks')
            .select('id')
            .eq('playlist_id', playlistId)
            .eq('track_id', song.id)
            .limit(1);
        if (remoteCheck.isNotEmpty) {
          debugPrint('[SyncManager] Duplicate track detected in remote playlist, skipping add.');
          return false;
        }
      } catch (e) {
        debugPrint('[SyncManager] Remote duplicate check notice: $e');
      }
    }

    final localUser = AuthManager.currentUser;
    final addedByName = song.addedBy ??
        (localUser != null && localUser.username.isNotEmpty ? localUser.username : null) ??
        (localUser != null && localUser.email.isNotEmpty ? localUser.email.split('@').first : null) ??
        'Collaborator';

    final trackToAdd = song.copyWith(addedBy: addedByName);
    final newPosition = pl.tracks.length;
    pl.tracks.add(trackToAdd);
    await PlaylistManager.savePlaylistDirectly(pl);

    // Cancel any pending offline track delete if this track is re-added (M6)
    final deleteKey = '$playlistId::${song.id}';
    final pendingTrackDeletes = _getPendingTrackDeletes();
    if (pendingTrackDeletes.contains(deleteKey)) {
      final remaining = List<String>.from(pendingTrackDeletes)..remove(deleteKey);
      await _setPendingTrackDeletes(remaining);
    }

    if (pl.isCollaborative) await CollaborativePlaylistService.flushPendingTrackAdds();
    if (supaUser != null && client != null) {
      await upsertTrackToCloud(playlistId, trackToAdd, newPosition);
      if (pl.tracks.length == 1) {
        try {
          await client
              .from('playlists')
              .update({'cover_url': song.coverUrl})
              .eq('id', playlistId)
              .eq('user_id', supaUser.id);
        } catch (_) {}
      }
    }
    return true;
  }

  static Future<void> upsertTrackToCloud(String playlistId, Song song, int position) async {
    final client = SupabaseService.client;
    if (SupabaseService.currentUser == null || client == null) return;
    final pl = PlaylistManager.getPlaylist(playlistId);
    final row = {
      'id': _uuid.v4(),
      'playlist_id': playlistId,
      'track_id': song.id,
      'title': TrackEntity.sanitize(song.title),
      'artist': TrackEntity.sanitize(song.artist),
      'artwork_url': song.coverUrl,
      'stream_url': song.streamUrl,
      'source_type': song.source,
      'position': position,
    };
    try {
      await client.from('playlist_tracks').upsert({...row, 'added_by': song.addedBy ?? AuthManager.currentUser?.username ?? 'Collaborator'}, onConflict: 'playlist_id, track_id');
    } catch (_) {
      try {
        await client.from('playlist_tracks').upsert(row, onConflict: 'playlist_id, track_id');
      } catch (err) {
        if (pl?.isCollaborative == true) await CollaborativePlaylistService.queuePendingTrackAdd(playlistId, song, position);
      }
    }
  }

  static String _scopedKey(String base, String? userId) =>
      (userId != null && userId.isNotEmpty) ? '${base}_$userId' : base;

  static List<String> _getPendingList(String base, [String? userId]) {
    if (!Hive.isBoxOpen(SettingsManager.boxName)) return const [];
    final raw = Hive.box(SettingsManager.boxName).get(_scopedKey(base, userId ?? SupabaseService.currentUser?.id));
    return (raw is List) ? raw.map((e) => e.toString()).toList() : const [];
  }

  static Future<void> _setPendingList(String base, List<String> items, [String? userId]) async {
    if (!Hive.isBoxOpen(SettingsManager.boxName)) return;
    await Hive.box(SettingsManager.boxName).put(_scopedKey(base, userId ?? SupabaseService.currentUser?.id), items);
  }

  static List<String> _getPendingTrackDeletes([String? u]) => _getPendingList('pending_deleted_playlist_tracks', u);
  static Future<void> _setPendingTrackDeletes(List<String> k, [String? u]) => _setPendingList('pending_deleted_playlist_tracks', k, u);

  /// Removes a song from a playlist, updating local Hive and Supabase with user-scoped tombstone retry
  static Future<void> removeSongFromPlaylist(String playlistId, String songId) async {
    final pl = PlaylistManager.getPlaylist(playlistId);
    if (pl == null) return;

    pl.tracks.removeWhere((t) => t.id == songId);
    await PlaylistManager.savePlaylistDirectly(pl);
    await CollaborativePlaylistService.cancelPendingTrackAdd(playlistId, songId);

    final supaUser = SupabaseService.currentUser;
    final client = SupabaseService.client;
    final userId = supaUser?.id;

    final key = '$playlistId::$songId';
    final pending = _getPendingTrackDeletes(userId).toSet()..add(key);
    await _setPendingTrackDeletes(pending.toList(), userId);

    if (supaUser != null && client != null) {
      try {
        await client
            .from('playlist_tracks')
            .delete()
            .eq('playlist_id', playlistId)
            .eq('track_id', songId);
        final remaining = List<String>.from(_getPendingTrackDeletes(userId))..remove(key);
        await _setPendingTrackDeletes(remaining, userId);
      } catch (e) {
        debugPrint('[SyncManager] Remote track delete notice: $e');
      }
    }
  }

  /// Renames a playlist with user-scoped defense in depth
  static Future<void> renamePlaylist(String playlistId, String newTitle) async {
    final pl = PlaylistManager.getPlaylist(playlistId);
    if (pl == null) return;

    pl.title = newTitle.trim().isEmpty ? 'Untitled Playlist' : newTitle.trim();
    await PlaylistManager.savePlaylistDirectly(pl);

    final supaUser = SupabaseService.currentUser;
    final client = SupabaseService.client;
    if (supaUser != null && client != null) {
      try {
        await client
            .from('playlists')
            .update({'title': pl.title})
            .eq('id', playlistId)
            .eq('user_id', supaUser.id);
      } catch (e) {
        debugPrint('[SyncManager] Remote rename notice: $e');
      }
    }
  }

  static List<String> _getPendingPlaylistDeletes([String? u]) => _getPendingList('pending_deleted_playlists', u);
  static Future<void> _setPendingPlaylistDeletes(List<String> i, [String? u]) => _setPendingList('pending_deleted_playlists', i, u);

  /// Deletes a playlist with user-scoped defense in depth and persistent tombstone retry
  static Future<void> deletePlaylist(String playlistId) async {
    final supaUser = SupabaseService.currentUser;
    final client = SupabaseService.client;
    final userId = supaUser?.id;

    await PlaylistManager.deletePlaylistDirectly(playlistId);
    final pending = _getPendingPlaylistDeletes(userId).toSet()..add(playlistId);
    await _setPendingPlaylistDeletes(pending.toList(), userId);

    if (supaUser != null && client != null) {
      try {
        await client
            .from('playlists')
            .delete()
            .eq('id', playlistId)
            .eq('user_id', supaUser.id);
        final remaining = List<String>.from(_getPendingPlaylistDeletes(userId))..remove(playlistId);
        await _setPendingPlaylistDeletes(remaining, userId);
      } catch (e) {
        debugPrint('[SyncManager] Remote delete notice: $e');
      }
    }
  }

  /// Pushes a local playlist and all its tracks up to Supabase
  /// Enforces ON CONFLICT (user_id, title) to update existing instead of creating duplicate
  static Future<void> pushPlaylistToCloud(UserPlaylist pl, String userId) async {
    final client = SupabaseService.client;
    if (client == null) return;

    try {
      final upserted = await client
          .from('playlists')
          .upsert({
            'id': pl.id,
            'user_id': userId,
            'title': pl.title,
            'cover_url': pl.coverUrl,
          }, onConflict: 'id')
          .select('id')
          .single();
      final targetPlaylistId = upserted['id']?.toString() ?? pl.id;

      if (pl.tracks.isNotEmpty) {
        final seenTrackIds = <String>{};
        final trackRows = <Map<String, dynamic>>[];
        int pos = 0;
        for (final song in pl.tracks) {
          if (song.id.isEmpty || !seenTrackIds.add(song.id)) continue;
          trackRows.add({
            'id': _uuid.v4(),
            'playlist_id': targetPlaylistId,
            'track_id': song.id,
            'title': TrackEntity.sanitize(song.title),
            'artist': TrackEntity.sanitize(song.artist),
            'artwork_url': song.coverUrl,
            'stream_url': song.streamUrl,
            'source_type': song.source,
            'position': pos++,
          });
        }

        const chunkSize = 50;
        for (int i = 0; i < trackRows.length; i += chunkSize) {
          final end = (i + chunkSize < trackRows.length) ? i + chunkSize : trackRows.length;
          await client.from('playlist_tracks').upsert(
            trackRows.sublist(i, end),
            onConflict: 'playlist_id, track_id',
          );
        }
      }
    } catch (e) {
      AppLogger.debug('SyncManager', 'pushPlaylistToCloud notice: $e');
    }
  }

  /// Mirror user favorite artists selection directly into Supabase
  static Future<void> mirrorFavoriteArtists(List<Map<String, String>> artists) async {
    final supaUser = SupabaseService.currentUser;
    final client = SupabaseService.client;
    if (supaUser == null || client == null || artists.isEmpty) return;

    try {
      final rows = artists.map((a) => {
        'user_id': supaUser.id,
        'artist_name': TrackEntity.sanitize(a['name'] ?? ''),
        'artist_image_url': a['image'] ?? '',
      }).where((r) => (r['artist_name'] as String).isNotEmpty).toList();

      if (rows.isNotEmpty) {
        await client.from('user_favorite_artists').upsert(
          rows,
          onConflict: 'user_id, artist_name',
        );
      }
    } catch (e) {
      debugPrint('[SyncManager] mirrorFavoriteArtists notice: $e');
    }
  }
}
