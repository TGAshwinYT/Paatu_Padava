import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/settings_manager.dart';
import '../fluid_mesh_gradient.dart';

/// Blurred fluid mesh artwork backdrop for [LyricsScreen].
class LyricsArtworkBackground extends StatelessWidget {
  final Song? song;

  const LyricsArtworkBackground({super.key, required this.song});

  @override
  Widget build(BuildContext context) {
    final activeSong = song;
    if (activeSong == null) {
      return Container(color: const Color(0xFF060B14));
    }

    final isDynamic = SettingsManager.isDynamicBackgroundEnabled;

    return Stack(
      fit: StackFit.expand,
      children: [
        StreamBuilder<bool>(
          stream: audioHandler.playerFacade.playingStream,
          initialData: audioHandler.player.playing,
          builder: (context, snapshot) {
            final isPlaying = snapshot.data ?? false;
            return RepaintBoundary(
              child: FluidMeshGradient(
                imageUrl: activeSong.coverUrl,
                blurSigma: 70.0,
                opacity: 0.70,
                animate: isDynamic && isPlaying,
              ),
            );
          },
        ),
        Container(color: const Color(0xFF060B14).withValues(alpha: 0.50)),
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xDD060B14),
                Color(0x33060B14),
                Color(0xEE060B14),
              ],
              stops: [0.0, 0.40, 1.0],
            ),
          ),
        ),
      ],
    );
  }
}
