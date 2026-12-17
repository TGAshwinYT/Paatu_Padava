import 'dart:math';
import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../logic/smart_shuffle_controller.dart';
import '../../../services/audio/player_handler.dart';
import '../../theme/app_dimensions.dart';
import '../save_queue_dialog.dart';

/// Header for [QueueSheet] showing queue counts, Smart Shuffle toggle,
/// Save-as-Playlist action, and Clear Queue button.
class QueueSheetHeader extends StatelessWidget {
  const QueueSheetHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final isCompactHeight = AppDimensions.isCompactHeight(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Drag indicator handle
        Center(
          child: Container(
            margin: EdgeInsets.only(
              top: isCompactHeight ? 8 : 12,
              bottom: isCompactHeight ? 4 : 8,
            ),
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),

        // Header with 3-State Smart Shuffle & Clear Actions
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 20,
            vertical: isCompactHeight ? 4 : 8,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: ValueListenableBuilder<List<Song>>(
                  valueListenable: audioHandler.playlistNotifier,
                  builder: (context, playlist, _) {
                    return ValueListenableBuilder<int>(
                      valueListenable: audioHandler.currentIndexNotifier,
                      builder: (context, currentIndex, _) {
                        final userQueue = audioHandler.queueHandler.userQueue;
                        final contextQueue = audioHandler.queueHandler.contextQueue;
                        final contextIndex = audioHandler.queueHandler.contextIndex;
                        final upcomingCount =
                            userQueue.length + max(0, contextQueue.length - contextIndex - 1);

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'Playback Queue',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              userQueue.isNotEmpty
                                  ? 'Next in queue (${userQueue.length}) • Drag to reorder'
                                  : 'Up Next ($upcomingCount) • Drag to reorder',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        );
                      },
                    );
                  },
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 3-State Spotify Smart Shuffle Button
                  ValueListenableBuilder<SmartShuffleMode>(
                    valueListenable: audioHandler.shuffleModeNotifier,
                    builder: (context, mode, _) {
                      IconData icon;
                      Color color;
                      String tooltip;

                      switch (mode) {
                        case SmartShuffleMode.off:
                          icon = Icons.shuffle_rounded;
                          color = const Color(0xFF64748B);
                          tooltip = 'Shuffle: Off (Tap to enable Standard)';
                          break;
                        case SmartShuffleMode.standard:
                          icon = Icons.shuffle_rounded;
                          color = const Color(0xFFA855F7);
                          tooltip = 'Shuffle: Standard (User Tracks, Tap for Smart)';
                          break;
                        case SmartShuffleMode.smart:
                          icon = Icons.auto_awesome_rounded;
                          color = const Color(0xFF1DB954);
                          tooltip = 'Smart Shuffle: Active (Recommendations Interleaved)';
                          break;
                      }

                      return IconButton(
                        icon: Icon(icon, color: color, size: 22),
                        tooltip: tooltip,
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                        onPressed: () {
                          audioHandler.toggleSmartShuffle();
                          final newMode = audioHandler.smartShuffleController.mode;
                          final msg = newMode == SmartShuffleMode.smart
                              ? '✨ Smart Shuffle Enabled: Recommendations will interleave'
                              : (newMode == SmartShuffleMode.standard
                                  ? '🔀 Standard Shuffle Enabled'
                                  : '➡️ Sequential Playback (Shuffle Off)');
                          ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
                          );
                        },
                      );
                    },
                  ),

                  // Save Queue as Playlist button
                  ValueListenableBuilder<List<Song>>(
                    valueListenable: audioHandler.playlistNotifier,
                    builder: (context, playlist, _) => IconButton(
                      icon: const Icon(Icons.bookmark_add_rounded, color: Colors.white70),
                      tooltip: 'Save Queue as Playlist',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                      onPressed: () {
                        if (playlist.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Queue is empty')),
                          );
                          return;
                        }
                        SaveQueueDialog.show(context, songs: playlist);
                      },
                    ),
                  ),

                  // Clear queue button
                  IconButton(
                    icon: const Icon(Icons.delete_sweep_rounded, color: Colors.white70),
                    tooltip: 'Clear Queue',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                    onPressed: () {
                      audioHandler.clearQueue();
                      Navigator.pop(context);
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
