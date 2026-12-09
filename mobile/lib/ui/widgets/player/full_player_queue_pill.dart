import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../theme/app_theme.dart';
import '../queue_sheet.dart';

/// Bottom "Up Next" queue pill for [FullPlayerScreen].
class FullPlayerQueuePill extends StatelessWidget {
  final double maxWidth;

  const FullPlayerQueuePill({
    super.key,
    required this.maxWidth,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<Song>>(
      valueListenable: audioHandler.playlistNotifier,
      builder: (context, playlist, _) {
        return ValueListenableBuilder<int>(
          valueListenable: audioHandler.currentIndexNotifier,
          builder: (context, currentIndex, _) {
            final upcomingTracks = (currentIndex >= 0 && currentIndex + 1 < playlist.length)
                ? playlist.sublist(currentIndex + 1)
                : <Song>[];
            final nextSong = upcomingTracks.isNotEmpty ? upcomingTracks.first : null;
            final upcomingCount = upcomingTracks.length;

            return InkWell(
              onTap: () => QueueSheet.show(context),
              borderRadius: BorderRadius.circular(20),
              child: Container(
                constraints: BoxConstraints(
                  maxWidth: maxWidth > 0
                      ? maxWidth
                      : (MediaQuery.sizeOf(context).width - (AppDimensions.isCompact(context) ? 28 : 48)),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFF131B2E),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: const Color(0xFF6366F1).withValues(alpha: 0.18),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.25),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: AppDimensions.clampedTextScaler(context, min: 0.85, max: 1.15),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.queue_music_rounded,
                        size: 18,
                        color: Color(0xFF818CF8),
                      ),
                      const SizedBox(width: 6),
                      if (nextSong != null) ...[
                        Text(
                          AppDimensions.isCompact(context) ? 'Next: ' : 'Up Next: ',
                          style: const TextStyle(
                            color: Color(0xFF818CF8),
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Flexible(
                          child: Text(
                            '${nextSong.title} • ${nextSong.artist}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (upcomingCount > 1) ...[
                          const SizedBox(width: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: const Color(0xFF6366F1).withValues(alpha: 0.25),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '+${upcomingCount - 1}',
                              style: const TextStyle(
                                color: Color(0xFFA5B4FC),
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ] else ...[
                        const Text(
                          'Queue (Empty)',
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                      const SizedBox(width: 6),
                      const Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: 16,
                        color: Color(0xFF94A3B8),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
