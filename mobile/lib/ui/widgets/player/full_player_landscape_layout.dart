import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../domain/models/song.dart';
import '../../screens/player/lyrics_screen.dart';
import '../../theme/app_dimensions.dart';
import 'full_player_queue_pill.dart';
import 'full_player_track_meta.dart';
import 'player_controls.dart';
import 'player_gesture_detector.dart';
import 'player_scrubber.dart';

/// Two-column landscape layout for [FullPlayerScreen] on compact-height viewports
/// (e.g. phones in landscape `640x360`–`932x430`).
class FullPlayerLandscapeLayout extends StatelessWidget {
  final Song song;
  final Widget Function(double size) artworkBuilder;
  final VoidCallback onDoubleTapArtwork;
  final VoidCallback onCollapse;
  final Widget castingBanner;

  const FullPlayerLandscapeLayout({
    super.key,
    required this.song,
    required this.artworkBuilder,
    required this.onDoubleTapArtwork,
    required this.onCollapse,
    required this.castingBanner,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Left Column: Square Artwork with swipe-down / double-tap gestures
        Expanded(
          flex: 5,
          child: RepaintBoundary(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final targetSize = (constraints.maxHeight * 0.88).clamp(
                  132.0,
                  constraints.maxWidth.clamp(132.0, 340.0),
                );
                return Center(
                  child: SizedBox(
                    width: targetSize,
                    height: targetSize,
                    child: PlayerGestureDetector(
                      onDoubleTap: onDoubleTapArtwork,
                      onCollapse: onCollapse,
                      child: artworkBuilder(targetSize),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        SizedBox(width: AppDimensions.isCompact(context) ? 12 : 20),

        // Right Column: Mode pill, Meta, Scrubber, Controls, Queue Pill
        Expanded(
          flex: 6,
          child: LayoutBuilder(
            builder: (context, rightConstraints) {
              return SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: rightConstraints.maxHeight),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _buildModeSelector(context),
                      FullPlayerTrackMeta(song: song),
                      PlayerScrubber(song: song),
                      castingBanner,
                      const RepaintBoundary(
                        child: PlayerControls(),
                      ),
                      FullPlayerQueuePill(maxWidth: rightConstraints.maxWidth),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildModeSelector(BuildContext context) {
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF1A152B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFFA855F7),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.music_note_rounded, size: 12, color: Colors.white),
                SizedBox(width: 4),
                Text(
                  'Song',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              HapticFeedback.selectionClick();
              LyricsScreen.open(context, song: song);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Text(
                'Lyrics',
                style: TextStyle(
                  color: Color(0xFF94A3B8),
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
