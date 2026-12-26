import '../../domain/models/song.dart';
import '../platform/app_logger.dart';
import 'playlist_manager.dart';
import 'sync_manager.dart';

/// BloomeeTunes-style automatic replacement of dead track IDs inside local
/// guest & account playlists once a verified playable copy is resolved.
class PlaylistTrackReplacer {
  static Future<int> replaceTrackInLocalPlaylists(
    String oldTrackId,
    Song replacement,
  ) async {
    if (oldTrackId.isEmpty || replacement.id.isEmpty || oldTrackId == replacement.id) {
      return 0;
    }
    int updatedCount = 0;

    Future<void> scanAndReplace(List<UserPlaylist> playlists, PlaylistScope scope) async {
      for (final pl in playlists) {
        var changed = false;
        final nextTracks = <Song>[];
        for (final t in pl.tracks) {
          if (t.id == oldTrackId) {
            nextTracks.add(
              replacement.copyWith(
                addedBy: t.addedBy ?? replacement.addedBy,
                coverUrl: t.coverUrl.isNotEmpty ? t.coverUrl : replacement.coverUrl,
                album: replacement.album.isNotEmpty ? replacement.album : t.album,
                duration: replacement.duration > 0 ? replacement.duration : t.duration,
              ),
            );
            changed = true;
          } else {
            nextTracks.add(t);
          }
        }
        if (changed) {
          pl.tracks
            ..clear()
            ..addAll(nextTracks);
          await PlaylistManager.savePlaylistDirectly(pl, scope: scope);
          if (scope == PlaylistScope.account) {
            await SyncManager.removeSongFromPlaylist(pl.id, oldTrackId);
            final newIdx = pl.tracks.indexWhere((t) => t.id == replacement.id);
            if (newIdx >= 0) {
              await SyncManager.upsertTrackToCloud(pl.id, pl.tracks[newIdx], newIdx);
            }
          }
          updatedCount++;
        }
      }
    }

    try {
      await scanAndReplace(PlaylistManager.getGuestPlaylists(), PlaylistScope.guest);
      await scanAndReplace(PlaylistManager.getAccountPlaylists(), PlaylistScope.account);
      if (updatedCount > 0) {
        AppLogger.log(
          'PlaylistTrackReplacer',
          'Replaced dead track $oldTrackId with ${replacement.id} (${replacement.source}) in $updatedCount playlist(s).',
        );
      }
    } catch (e) {
      AppLogger.debug('PlaylistTrackReplacer', 'Replacement notice: $e');
    }
    return updatedCount;
  }
}
