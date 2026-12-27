import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/history_manager.dart';
import '../../screens/library/history_screen.dart';
import '../../screens/library/listening_recap_screen.dart';
import '../../theme/app_theme.dart';
import '../common/song_options_sheet.dart';

/// Compact Spotify-inspired Recents shelf with Listening Stats shortcut and recent tracks.
class RecentsShelf extends StatelessWidget {
  final List<Song> recentSongs;
  final double cardWidth;

  const RecentsShelf({
    super.key,
    required this.recentSongs,
    required this.cardWidth,
  });

  @override
  Widget build(BuildContext context) {
    final padding = AppDimensions.screenPadding(context);
    final tileSize = (cardWidth * 0.78).clamp(92.0, 120.0);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.35);
    final listHeight = tileSize + 10.0 + (32.0 * textScale);
    final displaySongs = recentSongs.take(8).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(padding, 16, padding, 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Recents',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: AppColors.textWhite,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                      ),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.electricCyan,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: const Size(48, 36),
                ),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const HistoryScreen()),
                  );
                },
                child: const Text(
                  'Show all',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: listHeight,
          child: ListView.separated(
            padding: EdgeInsets.symmetric(horizontal: padding),
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: displaySongs.length + 1,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              if (index == 0) {
                return _ListeningStatsCard(size: tileSize);
              }
              final song = displaySongs[index - 1];
              return _RecentTrackCard(
                key: ValueKey('recent_${song.id}_$index'),
                song: song,
                queue: displaySongs,
                size: tileSize,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ListeningStatsCard extends StatelessWidget {
  final double size;

  const _ListeningStatsCard({required this.size});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const ListeningRecapScreen()),
        );
      },
      child: SizedBox(
        width: size,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                gradient: AppColors.neonGradient,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.surfaceBorderHighlight),
              ),
              child: const Center(
                child: Icon(Icons.bar_chart_rounded, color: AppColors.textWhite, size: 38),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Listening stats',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: AppColors.textWhite,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecentTrackCard extends StatelessWidget {
  final Song song;
  final List<Song> queue;
  final double size;

  const _RecentTrackCard({
    super.key,
    required this.song,
    required this.queue,
    required this.size,
  });

  @override
  Widget build(BuildContext context) {
    final cachePx = AppDimensions.memCachePhysical(context, size);
    return GestureDetector(
      onTap: () => audioHandler.playSong(song, queue: queue),
      onLongPress: () => SongOptionsSheet.show(
        context,
        song,
        onRemove: () => HistoryManager.removeSong(song.id),
        removeLabel: 'Remove from History',
      ),
      onSecondaryTap: () => SongOptionsSheet.show(
        context,
        song,
        onRemove: () => HistoryManager.removeSong(song.id),
        removeLabel: 'Remove from History',
      ),
      child: SizedBox(
        width: size,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: size,
                height: size,
                child: song.coverUrl.isNotEmpty
                    ? CachedNetworkImage(
                        imageUrl: song.coverUrl,
                        fit: BoxFit.cover,
                        memCacheWidth: cachePx,
                        memCacheHeight: cachePx,
                        placeholder: (_, __) => Container(color: AppColors.surfaceElevated),
                        errorWidget: (_, __, ___) => Container(
                          color: AppColors.surfaceElevated,
                          child: const Icon(Icons.music_note_rounded, color: AppColors.textMuted),
                        ),
                      )
                    : Container(
                        color: AppColors.surfaceElevated,
                        child: const Icon(Icons.music_note_rounded, color: AppColors.textMuted),
                      ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              song.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: AppColors.textWhite,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}
