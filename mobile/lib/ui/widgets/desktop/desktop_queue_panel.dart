import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../theme/app_theme.dart';
import '../cover_art_image.dart';

/// Virtualized 120 Hz desktop Queue panel for the right-hand `DesktopShell` pane.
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
                padding: const EdgeInsets.symmetric(vertical: 8),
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
    );
  }
}
