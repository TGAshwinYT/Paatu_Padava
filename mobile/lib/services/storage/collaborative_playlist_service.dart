import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../domain/models/track_entity.dart';
import '../../domain/models/song.dart';
import 'playlist_manager.dart';
import 'settings_manager.dart';
import '../auth/supabase_service.dart';
import '../platform/app_logger.dart';

/// Real-time Collaborative Playlist Coordinator.
/// Manages invite code generation, join flows, and live Supabase Realtime
/// subscriptions for instant multi-user playlist synchronization.
class CollaborativePlaylistService {
  static final Random _random = Random.secure();

  /// Generates a cryptographically random 12-character alphanumeric invite code (e.g. "PP-9K2M7X4P8Q2W")
  static String generateInviteCode() {
    const chars = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ'; // excludes ambiguous chars 0, 1, I, O
    final randStr = String.fromCharCodes(
      Iterable.generate(12, (_) => chars.codeUnitAt(_random.nextInt(chars.length))),
    );
    return 'PP-$randStr';
  }

  static const String _pendingAddsKey = 'pending_collab_track_adds';
  static const Uuid _uuid = Uuid();

  static String _scopedPendingAddsKey() {
    final uid = SupabaseService.currentUser?.id;
    return (uid != null && uid.isNotEmpty) ? '${_pendingAddsKey}_$uid' : _pendingAddsKey;
  }

  /// Queues a failed collaborative track addition in Hive so it replays before the next refresh.
  static Future<void> queuePendingTrackAdd(String playlistId, Song song, int position) async {
    if (!Hive.isBoxOpen(SettingsManager.boxName)) return;
    final box = Hive.box(SettingsManager.boxName);
    final key = _scopedPendingAddsKey();
    final raw = box.get(key);
    final list = (raw is List) ? raw.map((e) => Map<String, dynamic>.from(e as Map)).toList() : <Map<String, dynamic>>[];
    list.removeWhere((m) => m['playlist_id'] == playlistId && m['track_id'] == song.id);
    list.add({
      'playlist_id': playlistId,
      'track_id': song.id,
      'title': TrackEntity.sanitize(song.title),
      'artist': TrackEntity.sanitize(song.artist),
      'artwork_url': song.coverUrl,
      'stream_url': song.streamUrl,
      'source_type': song.source,
      'position': position,
      'added_by': song.addedBy,
    });
    await box.put(key, list);
  }

  /// Cancels any queued collaborative track add when the track is removed offline (M6).
  static Future<void> cancelPendingTrackAdd(String playlistId, String trackId) async {
    if (!Hive.isBoxOpen(SettingsManager.boxName)) return;
    final box = Hive.box(SettingsManager.boxName);
    final key = _scopedPendingAddsKey();
    final raw = box.get(key);
    if (raw is! List || raw.isEmpty) return;
    final list = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final before = list.length;
    list.removeWhere((m) => m['playlist_id'] == playlistId && m['track_id'] == trackId);
    if (list.length != before) {
      await box.put(key, list);
    }
  }

  /// Replays queued collaborative track additions before refreshing from cloud.
  static Future<void> flushPendingTrackAdds() async {
    final client = SupabaseService.client;
    if (client == null || !Hive.isBoxOpen(SettingsManager.boxName)) return;
    final box = Hive.box(SettingsManager.boxName);
    final key = _scopedPendingAddsKey();
    final raw = box.get(key);
    if (raw is! List || raw.isEmpty) return;
    final remaining = <Map<String, dynamic>>[];
    for (final item in raw) {
      final m = Map<String, dynamic>.from(item as Map);
      try {
        await client.from('playlist_tracks').upsert({
          'id': _uuid.v4(),
          ...m,
        }, onConflict: 'playlist_id, track_id');
      } catch (_) {
        remaining.add(m);
      }
    }
    await box.put(key, remaining);
  }

  /// Enables collaboration on an existing playlist, generating a sharable invite code.
  /// Returns null (without saving an unusable code) for guests or if cloud update fails.
  static Future<UserPlaylist?> enableCollaboration(String playlistId) async {
    final playlist = PlaylistManager.getPlaylist(playlistId);
    if (playlist == null) return null;

    final client = SupabaseService.client;
    final supaUser = SupabaseService.currentUser;
    if (client == null || supaUser == null || supaUser.isAnonymous) {
      debugPrint('[CollaborativePlaylistService] enableCollaboration requires a signed-in cloud account.');
      return null;
    }

    final code = playlist.inviteCode ?? generateInviteCode();
    try {
      await client.from('playlists').update({
        'is_public': true,
        'is_collaborative': true,
        'invite_code': code,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', playlistId).eq('user_id', supaUser.id);
    } catch (e) {
      debugPrint('[CollaborativePlaylistService] enableCollaboration cloud update failed: $e');
      return null;
    }

    final updated = playlist.copyWith(
      isCollaborative: true,
      inviteCode: code,
    );
    await PlaylistManager.savePlaylistDirectly(updated);
    return updated;
  }

  /// Disables collaboration on a playlist and revokes its invite code / public flag.
  static Future<UserPlaylist?> disableCollaboration(String playlistId) async {
    final playlist = PlaylistManager.getPlaylist(playlistId);
    if (playlist == null) return null;

    final updated = UserPlaylist(
      id: playlist.id,
      title: playlist.title,
      createdAt: playlist.createdAt,
      tracks: playlist.tracks,
      isCollaborative: false,
      inviteCode: null,
      ownerId: playlist.ownerId,
      isBlend: playlist.isBlend,
      blendPartnerName: playlist.blendPartnerName,
      tasteMatchScore: playlist.tasteMatchScore,
    );

    // Save locally
    await PlaylistManager.savePlaylistDirectly(updated);

    // Update in Supabase cloud
    final client = SupabaseService.client;
    final supaUser = SupabaseService.currentUser;
    if (client != null && supaUser != null && !supaUser.isAnonymous) {
      try {
        await client.from('playlists').update({
          'is_public': false,
          'is_collaborative': false,
          'invite_code': null,
          'updated_at': DateTime.now().toIso8601String(),
        }).eq('id', playlistId).eq('user_id', supaUser.id);
      } catch (e) {
        debugPrint('[CollaborativePlaylistService] disableCollaboration cloud notice: $e');
      }
    }

    return updated;
  }

  /// Joins a collaborative playlist using an invite code and pulls its tracks
  static Future<UserPlaylist> joinPlaylistByCode(String rawCode) async {
    final cleanCode = rawCode.trim().toUpperCase();
    if (cleanCode.isEmpty) {
      throw Exception('Please enter a valid invite code');
    }

    final client = SupabaseService.client;
    if (client == null) {
      throw Exception('Cloud sync is offline. Sign in to join collaborative playlists.');
    }

    // 1. Query playlist by invite_code with joined tracks (with resilient fallback for added_by column)
    List<dynamic> rows;
    try {
      rows = await client
          .from('playlists')
          .select('id, user_id, title, cover_url, is_collaborative, invite_code, created_at, playlist_tracks(id, track_id, title, artist, artwork_url, stream_url, source_type, position, added_by)')
          .eq('invite_code', cleanCode)
          .eq('is_collaborative', true)
          .limit(1);
    } catch (e) {
      AppLogger.log('CollaborativePlaylistService', 'Column added_by select fallback: $e');
      rows = await client
          .from('playlists')
          .select('id, user_id, title, cover_url, is_collaborative, invite_code, created_at, playlist_tracks(id, track_id, title, artist, artwork_url, stream_url, source_type, position)')
          .eq('invite_code', cleanCode)
          .eq('is_collaborative', true)
          .limit(1);
    }

    if (rows.isEmpty) {
      throw Exception('No collaborative playlist found for code "$cleanCode"');
    }

    final row = rows.first;
    final plId = row['id']?.toString() ?? '';
    final plTitle = TrackEntity.sanitize(row['title'], fallback: 'Shared Playlist');
    final createdAtStr = row['created_at']?.toString();
    final createdAtMs = createdAtStr != null
        ? (DateTime.tryParse(createdAtStr)?.millisecondsSinceEpoch ?? DateTime.now().millisecondsSinceEpoch)
        : DateTime.now().millisecondsSinceEpoch;

    final List<dynamic> rawTracks = row['playlist_tracks'] as List<dynamic>? ?? [];
    rawTracks.sort((a, b) => ((a['position'] ?? 0) as num).compareTo((b['position'] ?? 0) as num));

    final List<Song> tracks = rawTracks.map((t) {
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

    final playlist = UserPlaylist(
      id: plId,
      title: plTitle,
      createdAt: createdAtMs,
      tracks: tracks,
      isCollaborative: true,
      inviteCode: cleanCode,
      ownerId: row['user_id']?.toString(),
    );

    // Save into local Hive cache
    await PlaylistManager.savePlaylistDirectly(playlist);

    return playlist;
  }

  /// Subscribes to Supabase Realtime Postgres Changes for a collaborative playlist.
  /// Fires [onTracksUpdated] immediately when any collaborator adds, deletes, or reorders tracks.
  /// Fires [onConnectionStatusChanged] when channel connects, disconnects, or reconnects.
  static RealtimeChannel? subscribeToPlaylist({
    required String playlistId,
    required void Function(List<Song> updatedTracks) onTracksUpdated,
    void Function(bool isConnected)? onConnectionStatusChanged,
  }) {
    final client = SupabaseService.client;
    if (client == null) return null;

    try {
      final channel = client.channel('collab:$playlistId');

      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'playlist_tracks',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'playlist_id',
          value: playlistId,
        ),
        callback: (payload) async {
          debugPrint('[CollaborativePlaylistService] Realtime update event received on playlist $playlistId');
          await _fetchAndBroadcastTracks(client, playlistId, onTracksUpdated);
        },
      );

      channel.subscribe((status, [error]) async {
        debugPrint('[CollaborativePlaylistService] Subscription status for $playlistId: $status (error: $error)');
        final isSubscribed = status == RealtimeSubscribeStatus.subscribed;
        onConnectionStatusChanged?.call(isSubscribed);

        if (isSubscribed) {
          // Reconcile on initial connect or after reconnecting from network drop
          await _fetchAndBroadcastTracks(client, playlistId, onTracksUpdated);
        }
      });

      return channel;
    } catch (e) {
      debugPrint('[CollaborativePlaylistService] Subscription error: $e');
      return null;
    }
  }

  /// Refetches tracks from Supabase, updates local Hive cache, and notifies listeners.
  static Future<void> _fetchAndBroadcastTracks(
    SupabaseClient client,
    String playlistId,
    void Function(List<Song> updatedTracks) onTracksUpdated,
  ) async {
    try {
      await flushPendingTrackAdds();
      final pendingDeleteKeys = <String>{};
      if (Hive.isBoxOpen(SettingsManager.boxName)) {
        final box = Hive.box(SettingsManager.boxName);
        final uid = SupabaseService.currentUser?.id;
        final key = (uid != null && uid.isNotEmpty)
            ? 'pending_deleted_playlist_tracks_$uid'
            : 'pending_deleted_playlist_tracks';
        final raw = box.get(key);
        if (raw is List) {
          final remaining = <String>[];
          for (final entry in raw.map((e) => e.toString())) {
            if (entry.startsWith('$playlistId::')) {
              final tid = entry.substring(playlistId.length + 2);
              try {
                await client.from('playlist_tracks').delete().eq('playlist_id', playlistId).eq('track_id', tid);
              } catch (_) {
                remaining.add(entry);
                pendingDeleteKeys.add(entry);
              }
            } else {
              remaining.add(entry);
            }
          }
          await box.put(key, remaining);
        }
      }
      List<dynamic> trackRows;
      try {
        trackRows = await client
            .from('playlist_tracks')
            .select('id, track_id, title, artist, artwork_url, stream_url, source_type, position, added_by')
            .eq('playlist_id', playlistId)
            .order('position', ascending: true);
      } catch (e) {
        AppLogger.log('CollaborativePlaylistService', 'playlist_tracks added_by select fallback: $e');
        trackRows = await client
            .from('playlist_tracks')
            .select('id, track_id, title, artist, artwork_url, stream_url, source_type, position')
            .eq('playlist_id', playlistId)
            .order('position', ascending: true);
      }

      final updatedSongs = trackRows
          .where((t) => !pendingDeleteKeys.contains('$playlistId::${t['track_id']?.toString() ?? ''}'))
          .map((t) {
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

      // Update local playlist
      final local = PlaylistManager.getPlaylist(playlistId);
      if (local != null) {
        final newLocal = local.copyWith(tracks: updatedSongs);
        await PlaylistManager.savePlaylistDirectly(newLocal);
      }

      onTracksUpdated(updatedSongs);
    } catch (e) {
      debugPrint('[CollaborativePlaylistService] Refresh tracks error: $e');
    }
  }

  /// Unsubscribes from Realtime channel safely
  static void unsubscribe(RealtimeChannel? channel) {
    if (channel == null) return;
    try {
      SupabaseService.client?.removeChannel(channel);
    } catch (e) {
      AppLogger.log('CollaborativePlaylistService', 'Channel unsubscribe notice: $e');
    }
  }
}
