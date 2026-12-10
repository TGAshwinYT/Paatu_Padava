import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/download_manager.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../../services/storage/playlist_manager.dart';
import '../../screens/library/playlist_screen.dart';
import '../../theme/app_theme.dart';
import '../../widgets/cover_art_image.dart';
import '../../widgets/desktop/desktop_shell_scope.dart';

/// Desktop-native Library view with filter pills, playlist grid, and virtualized track list.
class DesktopLibraryView extends StatefulWidget {
  final String initialFilter;
  const DesktopLibraryView({super.key, this.initialFilter = 'all'});

  @override
  State<DesktopLibraryView> createState() => _DesktopLibraryViewState();
}

class _DesktopLibraryViewState extends State<DesktopLibraryView> {
  late String _filter = widget.initialFilter;

  @override
  void didUpdateWidget(DesktopLibraryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialFilter != widget.initialFilter) {
      _filter = widget.initialFilter;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('Your Library', style: TextStyle(color: AppColors.textWhite, fontSize: 24, fontWeight: FontWeight.w800)),
                const SizedBox(width: 24),
                for (final item in const [('all', 'Playlists'), ('liked', 'Liked Songs'), ('downloads', 'Downloads')])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(item.$2),
                      selected: _filter == item.$1,
                      onSelected: (_) {
                        final nav = DesktopShellScope.maybeOf(context)?.navController;
                        if (nav != null) {
                          final tab = item.$1 == 'all' ? 'library' : item.$1;
                          nav.selectTab(tab);
                        } else {
                          setState(() => _filter = item.$1);
                        }
                      },
                      selectedColor: AppColors.neonViolet.withValues(alpha: 0.25),
                      backgroundColor: AppColors.surfaceElevated,
                      labelStyle: TextStyle(
                        color: _filter == item.$1 ? AppColors.textWhite : AppColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_filter == 'liked') {
      return ValueListenableBuilder<List<Song>>(
        valueListenable: FavoritesManager.favoritesNotifier,
        builder: (_, songs, __) => _buildTrackTable(songs, 'No liked songs yet.'),
      );
    }
    if (_filter == 'downloads') {
      return ValueListenableBuilder<List<Song>>(
        valueListenable: DownloadManager.downloadedSongsNotifier,
        builder: (_, songs, __) => _buildTrackTable(songs, 'No downloaded songs yet.'),
      );
    }
    return ValueListenableBuilder(
      valueListenable: PlaylistManager.playlistsNotifier,
      builder: (context, playlists, _) {
        if (playlists.isEmpty) {
          return const Center(child: Text('No playlists yet.', style: TextStyle(color: AppColors.textMuted)));
        }
        return GridView.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 220,
            mainAxisSpacing: 16,
            crossAxisSpacing: 16,
            childAspectRatio: 0.88,
          ),
          itemCount: playlists.length,
          itemBuilder: (context, i) {
            final p = playlists[i];
            return InkWell(
              borderRadius: BorderRadius.circular(14),
              mouseCursor: SystemMouseCursors.click,
              onTap: () {
                final nav = DesktopShellScope.maybeOf(context)?.navController;
                if (nav != null) {
                  nav.pushRoute((_) => PlaylistScreen(playlistId: p.id, playlistTitle: p.title));
                }
              },
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.surfaceDark,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          gradient: AppColors.cardGradient,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.queue_music_rounded, color: AppColors.neonViolet, size: 42),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: AppColors.textWhite, fontWeight: FontWeight.w700, fontSize: 14)),
                    Text('${p.tracks.length} tracks',
                        style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildTrackTable(List<Song> songs, String emptyMsg) {
    if (songs.isEmpty) {
      return Center(child: Text(emptyMsg, style: const TextStyle(color: AppColors.textMuted)));
    }
    return ListView.builder(
      itemCount: songs.length,
      itemExtent: 64.0,
      itemBuilder: (context, i) {
        final s = songs[i];
        return RepaintBoundary(
          child: InkWell(
            mouseCursor: SystemMouseCursors.click,
            onTap: () => audioHandler.playSong(s, queue: songs),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  SizedBox(width: 32, child: Text('${i + 1}', style: const TextStyle(color: AppColors.textMuted, fontSize: 12))),
                  CoverArtImage(song: s, width: 44, height: 44, borderRadius: BorderRadius.circular(8)),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 4,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: AppColors.textWhite, fontSize: 13.5, fontWeight: FontWeight.w600)),
                        Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                      ],
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Text(s.album, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5)),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
