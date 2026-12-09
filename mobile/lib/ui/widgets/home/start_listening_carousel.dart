import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../theme/app_theme.dart';

/// Clean 3-row horizontal swipeable "Start listening" session carousel in Paatu Padava's theme.
class StartListeningCarousel extends StatelessWidget {
  final List<Song> songs;
  final String subtitle;

  const StartListeningCarousel({
    super.key,
    required this.songs,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    if (songs.isEmpty) return const SizedBox.shrink();

    final padding = AppDimensions.screenPadding(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final columnWidth = (screenWidth * 0.84).clamp(260.0, 360.0);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.35);
    final rowHeight = 58.0 * textScale;
    final listHeight = (rowHeight * 3) + 16.0;

    final List<List<Song>> columns = [];
    for (int i = 0; i < songs.length; i += 3) {
      columns.add(songs.sublist(i, (i + 3 > songs.length) ? songs.length : i + 3));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(padding, 18, padding, 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: AppColors.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Start listening',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            color: AppColors.textWhite,
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                          ),
                    ),
                  ],
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.electricCyan,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: const Size(48, 36),
                ),
                onPressed: () => audioHandler.playSong(songs.first, queue: songs),
                child: const Text(
                  'Play All',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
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
            itemCount: columns.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (context, colIndex) {
              final columnSongs = columns[colIndex];
              return SizedBox(
                width: columnWidth,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  children: columnSongs.map((song) {
                    return _StartTrackRow(
                      key: ValueKey('start_${colIndex}_${song.id}'),
                      song: song,
                      queue: songs,
                      height: rowHeight,
                    );
                  }).toList(),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _StartTrackRow extends StatelessWidget {
  final Song song;
  final List<Song> queue;
  final double height;

  const _StartTrackRow({
    super.key,
    required this.song,
    required this.queue,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    final cachePx = AppDimensions.memCachePhysical(context, 48);
    return SizedBox(
      height: height,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => audioHandler.playSong(song, queue: queue),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: song.coverUrl.isNotEmpty
                        ? CachedNetworkImage(
                            imageUrl: song.coverUrl,
                            fit: BoxFit.cover,
                            memCacheWidth: cachePx,
                            memCacheHeight: cachePx,
                            placeholder: (_, __) => Container(color: AppColors.surfaceElevated),
                            errorWidget: (_, __, ___) => Container(
                              color: AppColors.surfaceElevated,
                              child: const Icon(Icons.music_note_rounded, color: AppColors.textMuted, size: 20),
                            ),
                          )
                        : Container(
                            color: AppColors.surfaceElevated,
                            child: const Icon(Icons.music_note_rounded, color: AppColors.textMuted, size: 20),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: AppColors.textWhite,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: AppColors.textSecondary,
                              fontSize: 11.5,
                            ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.playlist_add_rounded, color: AppColors.textSecondary, size: 20),
                  tooltip: 'Add to queue',
                  onPressed: () {
                    audioHandler.addToQueue(song);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Added "${song.title}" to queue'),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
