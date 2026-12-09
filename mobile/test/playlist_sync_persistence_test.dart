import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/domain/models/user_playlist.dart';
import 'package:paatu_padava_mobile/services/storage/sync_manager.dart';

Song _makeSong(String id, String title) => Song(
      id: id,
      title: title,
      artist: 'Anirudh Ravichander',
      album: 'Vikram',
      duration: 210,
      coverUrl: 'https://example.com/$id.jpg',
      source: 'saavn',
    );

void main() {
  group('SyncManager.reconcileLocalAndRemotePlaylists', () {
    test('preserves unsynced local playlist when ownerId is null', () {
      final unsyncedLocal = UserPlaylist(
        id: 'local-1',
        title: 'Offline Mix',
        createdAt: 1000,
        tracks: [_makeSong('s1', 'Hukum'), _makeSong('s2', 'Vikram')],
        ownerId: null,
      );

      final pushed = <UserPlaylist>[];
      final result = SyncManager.reconcileLocalAndRemotePlaylists(
        remoteMap: const {},
        localPlaylists: [unsyncedLocal],
        userId: 'user-123',
        onNeedsCloudPush: pushed.add,
      );

      expect(result.length, 1);
      expect(result.first.id, 'local-1');
      expect(result.first.ownerId, 'user-123');
      expect(result.first.tracks.map((t) => t.id), ['s1', 's2']);
      expect(pushed.length, 1);
      expect(pushed.first.id, 'local-1');
    });

    test('does not leak playlist owned by a different user', () {
      final otherUserPlaylist = UserPlaylist(
        id: 'other-1',
        title: 'Other User',
        createdAt: 1000,
        tracks: [_makeSong('s1', 'Hukum')],
        ownerId: 'user-999',
      );

      final result = SyncManager.reconcileLocalAndRemotePlaylists(
        remoteMap: const {},
        localPlaylists: [otherUserPlaylist],
        userId: 'user-123',
      );

      expect(result, isEmpty);
    });

    test('merges local-only tracks into existing remote playlist', () {
      final remote = UserPlaylist(
        id: 'pl-1',
        title: 'Road Trip',
        createdAt: 1000,
        tracks: [_makeSong('s1', 'Track 1')],
        ownerId: 'user-123',
      );
      final local = UserPlaylist(
        id: 'pl-1',
        title: 'Road Trip',
        createdAt: 1000,
        tracks: [_makeSong('s1', 'Track 1'), _makeSong('s2', 'Track 2')],
        ownerId: 'user-123',
      );

      final missingTracks = <String>[];
      final result = SyncManager.reconcileLocalAndRemotePlaylists(
        remoteMap: {'pl-1': remote},
        localPlaylists: [local],
        userId: 'user-123',
        onTrackMissingOnCloud: (_, track) => missingTracks.add(track.id),
      );

      expect(result.length, 1);
      expect(result.first.tracks.map((t) => t.id), ['s1', 's2']);
      expect(missingTracks, ['s2']);
    });
  });
}
