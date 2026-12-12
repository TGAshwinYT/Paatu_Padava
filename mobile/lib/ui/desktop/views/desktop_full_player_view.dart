import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import '../../../domain/models/song.dart';
import '../../../logic/smart_shuffle_controller.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../theme/app_theme.dart';
import '../../widgets/cover_art_image.dart';
import '../../widgets/fluid_mesh_gradient.dart';
import '../../widgets/desktop/desktop_lyrics_panel.dart';
import '../../widgets/desktop/desktop_queue_panel.dart';

/// 2-column BloomeeTunes-style Desktop Now Playing view:
/// Left: 300x300 cover art + ambient gradient + transport controls.
/// Right: live moving synced lyrics / queue switcher.
class DesktopFullPlayerView extends StatefulWidget {
  const DesktopFullPlayerView({super.key});

  @override
  State<DesktopFullPlayerView> createState() => _DesktopFullPlayerViewState();
}

class _DesktopFullPlayerViewState extends State<DesktopFullPlayerView> {
  String _rightTab = 'lyrics';
  double? _draggingScrubMs;

  String _formatDuration(Duration d) {
    final total = d.inSeconds.clamp(0, 359999);
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    if (!isAudioHandlerInitialized) {
      return const Scaffold(
        backgroundColor: AppColors.bgDark,
        body: Center(child: Text('No active track', style: TextStyle(color: AppColors.textMuted))),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: ValueListenableBuilder<Song?>(
                valueListenable: audioHandler.currentSongNotifier,
                builder: (context, song, _) {
                  return StreamBuilder<PlaybackState>(
                    stream: audioHandler.playbackState,
                    builder: (context, snap) {
                      final playing = snap.data?.playing ?? false;
                      return FluidMeshGradient(
                        imageUrl: song?.coverUrl,
                        animate: playing,
                        child: const SizedBox.expand(),
                      );
                    },
                  );
                },
              ),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.45, -0.3),
                radius: 1.1,
                colors: [
                  AppColors.neonViolet.withValues(alpha: 0.14),
                  AppColors.electricCyan.withValues(alpha: 0.05),
                  Colors.black.withValues(alpha: 0.55),
                ],
              ),
            ),
            child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Close Full Player',
                    icon: const Icon(Icons.keyboard_arrow_down_rounded, color: AppColors.textWhite, size: 28),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'Now Playing',
                    style: TextStyle(color: AppColors.textSecondary, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth < 820) {
                    return Column(
                      children: [
                        Expanded(flex: 5, child: _buildLeftStage(context)),
                        Container(height: 1, color: Colors.white.withValues(alpha: 0.06)),
                        Expanded(flex: 5, child: _buildRightTabs()),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(flex: 5, child: _buildLeftStage(context)),
                      Container(width: 1, color: Colors.white.withValues(alpha: 0.06)),
                      Expanded(flex: 5, child: _buildRightTabs()),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
        ],
      ),
    );
  }

  Widget _buildLeftStage(BuildContext context) {
    return ValueListenableBuilder<Song?>(
      valueListenable: audioHandler.currentSongNotifier,
      builder: (context, song, _) {
        if (song == null) {
          return const Center(child: Text('Nothing playing', style: TextStyle(color: AppColors.textMuted)));
        }
        return LayoutBuilder(
          builder: (context, constraints) {
            final isCompactHeight = constraints.maxHeight < 340;
            final isNarrowWidth = constraints.maxWidth < 460;
            final artSize = (constraints.maxHeight - (isCompactHeight ? 150 : 230))
                .clamp(isCompactHeight ? 68.0 : 140.0, 300.0);
            final vPad = isCompactHeight ? 8.0 : 16.0;
            final hPad = isNarrowWidth ? 20.0 : 40.0;
            return SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: (constraints.maxHeight - (vPad * 2)).clamp(0.0, double.infinity),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Hero(
                      tag: 'desktop_active_cover_${song.id}',
                      child: CoverArtImage(
                        song: song,
                        width: artSize,
                        height: artSize,
                        borderRadius: BorderRadius.circular(isCompactHeight ? 12 : 20),
                      ),
                    ),
              SizedBox(height: isCompactHeight ? 10 : 24),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            song.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: AppColors.textWhite, fontSize: 20, fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            song.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: AppColors.textSecondary, fontSize: 14),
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
                            color: fav ? AppColors.neonViolet : AppColors.textSecondary,
                          ),
                          onPressed: () => FavoritesManager.toggleFavorite(song),
                        );
                      },
                    ),
                  ],
                ),
              ),
              SizedBox(height: isCompactHeight ? 6 : 16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: StreamBuilder<Duration?>(
                  stream: audioHandler.player.durationStream,
                  initialData: audioHandler.player.duration,
                  builder: (context, durSnap) {
                    final total = durSnap.data ?? audioHandler.player.duration ?? Duration.zero;
                    return StreamBuilder<Duration>(
                      stream: audioHandler.throttledPositionStream,
                      builder: (context, posSnap) {
                        final totalMs = total.inMilliseconds.toDouble().clamp(1.0, double.infinity);
                        final posMs = (_draggingScrubMs ??
                                (posSnap.data ?? audioHandler.player.position).inMilliseconds.toDouble())
                            .clamp(0.0, totalMs);
                        return Column(
                          children: [
                            Slider(
                              value: posMs,
                              secondaryTrackValue: audioHandler.player.bufferedPosition.inMilliseconds
                                  .toDouble()
                                  .clamp(0.0, totalMs),
                              min: 0.0,
                              max: totalMs,
                              activeColor: AppColors.electricCyan,
                              secondaryActiveColor: Colors.white24,
                              inactiveColor: Colors.white12,
                              onChanged: (v) => setState(() => _draggingScrubMs = v),
                              onChangeEnd: (v) {
                                setState(() => _draggingScrubMs = null);
                                audioHandler.seek(Duration(milliseconds: v.round()));
                              },
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(_formatDuration(Duration(milliseconds: posMs.round())),
                                      style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
                                  Text(_formatDuration(total),
                                      style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    );
                  },
                ),
              ),
              SizedBox(height: isCompactHeight ? 4 : 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ValueListenableBuilder<SmartShuffleMode>(
                    valueListenable: audioHandler.shuffleModeNotifier,
                    builder: (_, mode, __) => IconButton(
                      icon: Icon(Icons.shuffle_rounded,
                          color: mode != SmartShuffleMode.off ? AppColors.electricCyan : AppColors.textSecondary),
                      onPressed: audioHandler.toggleSmartShuffle,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_previous_rounded, color: AppColors.textWhite, size: 32),
                    onPressed: audioHandler.skipToPrevious,
                  ),
                  const SizedBox(width: 8),
                  StreamBuilder<PlaybackState>(
                    stream: audioHandler.playbackState,
                    builder: (_, snap) {
                      final playing = snap.data?.playing ?? false;
                      return Container(
                        width: 52,
                        height: 52,
                        decoration: const BoxDecoration(shape: BoxShape.circle, gradient: AppColors.neonGradient),
                        child: IconButton(
                          icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                              color: Colors.white, size: 30),
                          onPressed: playing ? audioHandler.pause : audioHandler.play,
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(Icons.skip_next_rounded, color: AppColors.textWhite, size: 32),
                    onPressed: audioHandler.skipToNext,
                  ),
                  StreamBuilder<LoopMode>(
                    stream: audioHandler.player.loopModeStream,
                    initialData: audioHandler.player.loopMode,
                    builder: (_, snap) {
                      final mode = snap.data ?? LoopMode.off;
                      return IconButton(
                        icon: Icon(
                          mode == LoopMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                          color: mode != LoopMode.off ? AppColors.electricCyan : AppColors.textSecondary,
                        ),
                        onPressed: audioHandler.toggleLoopMode,
                      );
                    },
                  ),
                ],
              ),
                ],
              ),
            ),
          );
          },
        );
      },
    );
  }

  Widget _buildRightTabs() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
          child: Row(
            children: [
              _TabPill(
                label: 'Synced Lyrics',
                selected: _rightTab == 'lyrics',
                onTap: () => setState(() => _rightTab = 'lyrics'),
              ),
              const SizedBox(width: 10),
              _TabPill(
                label: 'Up Next Queue',
                selected: _rightTab == 'queue',
                onTap: () => setState(() => _rightTab = 'queue'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _rightTab == 'lyrics' ? const DesktopLyricsPanel() : const DesktopQueuePanel(),
        ),
      ],
    );
  }
}

class _TabPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _TabPill({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      selectedColor: AppColors.neonViolet.withValues(alpha: 0.25),
      backgroundColor: AppColors.surfaceElevated,
      labelStyle: TextStyle(
        color: selected ? AppColors.textWhite : AppColors.textSecondary,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
    );
  }
}
