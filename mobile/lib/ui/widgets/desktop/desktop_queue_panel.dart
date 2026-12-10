import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../theme/app_theme.dart';
import '../cover_art_image.dart';

/// Virtualized 120 Hz desktop Queue panel with Now Playing hero card & actions.
class DesktopQueuePanel extends StatelessWidget {
  const DesktopQueuePanel({super.key});

  @override
  Widget build(BuildContext context) {
    if (!isAudioHandlerInitialized) {
      return const Center(
        child: Text('Audio initializing...', style: TextStyle(color: AppColors.textMuted)),
      );
    }

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildNowPlayingCard(),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 4),
            child: Row(
              children: [
                const Text(
                  'NEXT IN QUEUE',
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Smart Shuffle',
                  icon: const Icon(Icons.auto_awesome_rounded, size: 17, color: AppColors.electricCyan),
                  onPressed: audioHandler.toggleSmartShuffle,
                ),
              ],
            ),
          ),
          Expanded(
            child: ValueListenableBuilder<List<Song>>(
              valueListenable: audioHandler.playlistNotifier,
              builder: (context, queue, _) {
                if (queue.isEmpty) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Your queue is empty.\nPlay any song to build a mix.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                      ),
                    ),
                  );
                }

                return ValueListenableBuilder<int>(
                  valueListenable: audioHandler.currentIndexNotifier,
                  builder: (context, currentIndex, _) {
                    return ListView.builder(
                      itemCount: queue.length,
                      itemExtent: 64.0,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemBuilder: (context, index) {
                        final song = queue[index];
                        final isCurrent = index == currentIndex;
                        return InkWell(
                          mouseCursor: SystemMouseCursors.click,
                          onTap: () => audioHandler.skipToQueueItem(index),
                          child: Container(
                            color: isCurrent
                                ? AppColors.neonViolet.withValues(alpha: 0.14)
                                : Colors.transparent,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            child: Row(
                              children: [
                                CoverArtImage(
                                  song: song,
                                  width: 44,
                                  height: 44,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        song.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: isCurrent ? AppColors.electricCyan : AppColors.textWhite,
                                          fontSize: 13,
                                          fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                                        ),
                                      ),
                                      Text(
                                        song.artist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: AppColors.textMuted,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (isCurrent)
                                  const Icon(Icons.equalizer_rounded, size: 18, color: AppColors.electricCyan),
                              ],
                            ),
                          ),
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNowPlayingCard() {
    return ValueListenableBuilder<Song?>(
      valueListenable: audioHandler.currentSongNotifier,
      builder: (context, song, _) {
        if (song == null) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
          ),
          child: Row(
            children: [
              CoverArtImage(
                song: song,
                width: 48,
                height: 48,
                borderRadius: BorderRadius.circular(8),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textWhite,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
              ValueListenableBuilder<List<Song>>(
                valueListenable: FavoritesManager.favoritesNotifier,
                builder: (_, __, ___) {
                  final fav = FavoritesManager.isFavorite(song.id);
                  return IconButton(
                    icon: Icon(
                      fav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                      size: 18,
                      color: fav ? AppColors.neonViolet : AppColors.textSecondary,
                    ),
                    onPressed: () => FavoritesManager.toggleFavorite(song),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }
}
