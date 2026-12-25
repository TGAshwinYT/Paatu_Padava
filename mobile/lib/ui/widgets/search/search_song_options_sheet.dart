import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/download_manager.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../../services/storage/blacklist_manager.dart';
import '../../theme/app_theme.dart';
import '../add_to_playlist_dialog.dart';

class SearchSongOptionsSheet {
  static void show(BuildContext context, Song song) {
    final messenger = ScaffoldMessenger.of(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.radio_rounded, color: AppColors.neonViolet),
                title: const Text('Start Song Radio', style: TextStyle(color: Colors.white)),
                onTap: () {
                  Navigator.pop(sheetContext);
                  audioHandler.startSongRadio(song);
                  messenger.showSnackBar(
                    SnackBar(content: Text('Starting radio for "${song.title}"...')),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.playlist_play_rounded, color: AppColors.neonViolet),
                title: const Text('Play Next', style: TextStyle(color: Colors.white)),
                onTap: () {
                  audioHandler.insertNext(song);
                  Navigator.pop(sheetContext);
                  messenger.showSnackBar(
                    SnackBar(content: Text('Playing "${song.title}" next')),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.queue_music_rounded, color: Colors.white70),
                title: const Text('Add to Queue', style: TextStyle(color: Colors.white)),
                onTap: () {
                  audioHandler.addToQueue(song);
                  Navigator.pop(sheetContext);
                  messenger.showSnackBar(
                    SnackBar(content: Text('Added "${song.title}" to queue')),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.playlist_add_rounded, color: AppColors.electricCyan),
                title: const Text('Add to Playlist', style: TextStyle(color: Colors.white)),
                onTap: () {
                  Navigator.pop(sheetContext);
                  AddToPlaylistDialog.show(context, song);
                },
              ),
              ListTile(
                leading: const Icon(Icons.download_rounded, color: AppColors.electricCyan),
                title: const Text('Download Offline', style: TextStyle(color: Colors.white)),
                onTap: () {
                  DownloadManager.downloadSong(song);
                  Navigator.pop(sheetContext);
                },
              ),
              ListTile(
                leading: const Icon(Icons.favorite_border_rounded, color: AppColors.neonViolet),
                title: const Text('Like / Favorite', style: TextStyle(color: Colors.white)),
                onTap: () {
                  FavoritesManager.toggleFavorite(song);
                  Navigator.pop(sheetContext);
                },
              ),
              ListTile(
                leading: const Icon(Icons.block_rounded, color: Colors.redAccent),
                title: const Text("Don't play this song", style: TextStyle(color: Colors.white)),
                subtitle: const Text("Never recommend or autoplay this track", style: TextStyle(color: Colors.white54, fontSize: 12)),
                onTap: () {
                  Navigator.pop(sheetContext);
                  BlacklistManager.blacklistSong(song);
                  messenger.showSnackBar(
                    SnackBar(content: Text('Blocked "${song.title}". Won\'t play again.')),
                  );
                },
              ),
              if (song.primaryArtist.isNotEmpty && song.primaryArtist.toLowerCase() != 'various artists')
                ListTile(
                  leading: const Icon(Icons.person_off_rounded, color: Colors.redAccent),
                  title: Text('Don\'t play "${song.primaryArtist}"', style: const TextStyle(color: Colors.white)),
                  subtitle: const Text("Hide all tracks by this artist", style: TextStyle(color: Colors.white54, fontSize: 12)),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    BlacklistManager.blacklistArtist(song.primaryArtist);
                    messenger.showSnackBar(
                      SnackBar(content: Text('Blocked artist "${song.primaryArtist}".')),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}
