import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import '../../../domain/models/song.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../../services/audio/player_handler.dart';
import '../../../logic/smart_shuffle_controller.dart';
import '../../desktop/views/desktop_full_player_view.dart';
import '../../theme/app_theme.dart';
import '../cover_art_image.dart';
import '../party_mode_sheet.dart';
import '../player/player_equalizer_sheet.dart';
import '../add_to_playlist_dialog.dart';
import 'desktop_nav_controller.dart';

/// 84px Spotify-grade bottom player bar wrapped in `RepaintBoundary` so
/// scrub/position stream ticks never trigger repaints in the center pane or sidebars.
class DesktopPlayerBar extends StatefulWidget {
  final DesktopNavController navController;
  final String? activeRightPanel;
  final ValueChanged<String> onToggleRightPanel;

  const DesktopPlayerBar({
    super.key,
    required this.navController,
    required this.activeRightPanel,
    required this.onToggleRightPanel,
  });

  @override
  State<DesktopPlayerBar> createState() => _DesktopPlayerBarState();
}

class _DesktopPlayerBarState extends State<DesktopPlayerBar> {
  double? _draggingScrubMs;

  void _openFullPlayer() {
    Navigator.of(context, rootNavigator: true).push(
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => const DesktopFullPlayerView(),
        transitionDuration: const Duration(milliseconds: 220),
        reverseTransitionDuration: const Duration(milliseconds: 180),
        transitionsBuilder: (_, anim, __, child) => SlideTransition(
          position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(
            CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
          ),
          child: child,
        ),
      ),
    );
  }

  String _formatDuration(Duration d) {
    final totalSecs = d.inSeconds.clamp(0, 359999);
    final mins = (totalSecs ~/ 60).toString();
    final secs = (totalSecs % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    if (!isAudioHandlerInitialized) {
      return const SizedBox.shrink();
    }

    return RepaintBoundary(
      child: Container(
        height: 84,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: AppColors.surfaceElevated,
          border: Border(
            top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
          ),
        ),
        child: Row(
          children: [
            Expanded(flex: 3, child: _buildNowPlayingInfo()),
            Expanded(flex: 4, child: _buildTransportAndScrubber()),
            Expanded(flex: 3, child: _buildRightControls()),
          ],
        ),
      ),
    );
  }

  Widget _buildNowPlayingInfo() {
    return ValueListenableBuilder<Song?>(
      valueListenable: audioHandler.currentSongNotifier,
      builder: (context, song, _) {
        if (song == null) {
          return const Row(
            children: [
              Icon(Icons.music_note_rounded, color: AppColors.textMuted, size: 22),
              SizedBox(width: 10),
              Text(
                'Ready to play',
                style: TextStyle(color: AppColors.textMuted, fontSize: 13),
              ),
            ],
          );
        }

        return Row(
          children: [
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: _openFullPlayer,
                child: CoverArtImage(
                  song: song,
                  width: 52,
                  height: 52,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: InkWell(
                mouseCursor: SystemMouseCursors.click,
                onTap: _openFullPlayer,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textWhite,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            ValueListenableBuilder<List<Song>>(
              valueListenable: FavoritesManager.favoritesNotifier,
              builder: (context, _, __) {
                final isFav = FavoritesManager.isFavorite(song.id);
                return IconButton(
                  tooltip: isFav ? 'Remove from Liked Songs' : 'Save to Liked Songs',
                  icon: Icon(
                    isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                    color: isFav ? AppColors.neonViolet : AppColors.textSecondary,
                    size: 20,
                  ),
                  onPressed: () => FavoritesManager.toggleFavorite(song),
                );
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildTransportAndScrubber() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ValueListenableBuilder<SmartShuffleMode>(
              valueListenable: audioHandler.shuffleModeNotifier,
              builder: (context, mode, _) {
                final active = mode != SmartShuffleMode.off;
                return IconButton(
                  tooltip: 'Shuffle',
                  icon: Icon(
                    Icons.shuffle_rounded,
                    size: 19,
                    color: active ? AppColors.electricCyan : AppColors.textSecondary,
                  ),
                  onPressed: audioHandler.toggleSmartShuffle,
                );
              },
            ),
            IconButton(
              tooltip: 'Previous',
              icon: const Icon(Icons.skip_previous_rounded, color: AppColors.textWhite, size: 24),
              onPressed: audioHandler.skipToPrevious,
            ),
            const SizedBox(width: 4),
            StreamBuilder<PlaybackState>(
              stream: audioHandler.playbackState,
              builder: (context, snap) {
                final playing = snap.data?.playing ?? false;
                return Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const LinearGradient(
                      colors: [AppColors.neonViolet, AppColors.electricCyan],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.neonViolet.withValues(alpha: 0.35),
                        blurRadius: 10,
                      ),
                    ],
                  ),
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: playing ? 'Pause (Space)' : 'Play (Space)',
                    icon: Icon(
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 22,
                    ),
                    onPressed: playing ? audioHandler.pause : audioHandler.play,
                  ),
                );
              },
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Next',
              icon: const Icon(Icons.skip_next_rounded, color: AppColors.textWhite, size: 24),
              onPressed: audioHandler.skipToNext,
            ),
            StreamBuilder<LoopMode>(
              stream: audioHandler.player.loopModeStream,
              initialData: audioHandler.player.loopMode,
              builder: (context, snap) {
                final mode = snap.data ?? LoopMode.off;
                final isOne = mode == LoopMode.one;
                final isActive = mode != LoopMode.off;
                return IconButton(
                  tooltip: 'Repeat (${mode.name})',
                  icon: Icon(
                    isOne ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                    size: 19,
                    color: isActive ? AppColors.electricCyan : AppColors.textSecondary,
                  ),
                  onPressed: audioHandler.toggleLoopMode,
                );
              },
            ),
          ],
        ),
        SizedBox(
          height: 22,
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

                  return Row(
                    children: [
                      Text(
                        _formatDuration(Duration(milliseconds: posMs.round())),
                        style: const TextStyle(color: AppColors.textMuted, fontSize: 11),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
                            overlayShape: const RoundSliderOverlayShape(overlayRadius: 11),
                            activeTrackColor: AppColors.electricCyan,
                            secondaryActiveTrackColor: Colors.white24,
                            inactiveTrackColor: Colors.white12,
                            thumbColor: Colors.white,
                          ),
                          child: Slider(
                            value: posMs,
                            secondaryTrackValue: audioHandler.player.bufferedPosition.inMilliseconds
                                .toDouble()
                                .clamp(0.0, totalMs),
                            min: 0.0,
                            max: totalMs,
                            onChanged: (v) => setState(() => _draggingScrubMs = v),
                            onChangeEnd: (v) {
                              setState(() => _draggingScrubMs = null);
                              audioHandler.seek(Duration(milliseconds: v.round()));
                            },
                          ),
                        ),
                      ),
                      Text(
                        _formatDuration(total),
                        style: const TextStyle(color: AppColors.textMuted, fontSize: 11),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildRightControls() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        IconButton(
          tooltip: 'Equalizer & DSP',
          icon: const Icon(Icons.equalizer_rounded, size: 20, color: AppColors.textSecondary),
          onPressed: () => PlayerEqualizerSheet.show(context),
        ),
        IconButton(
          tooltip: 'PartySync',
          icon: const Icon(Icons.speaker_group_rounded, size: 20, color: AppColors.textSecondary),
          onPressed: () => showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            backgroundColor: Colors.transparent,
            builder: (_) => const PartyModeSheet(),
          ),
        ),
        IconButton(
          tooltip: 'Lyrics',
          icon: Icon(
            Icons.lyrics_rounded,
            size: 20,
            color: widget.activeRightPanel == 'lyrics'
                ? AppColors.electricCyan
                : AppColors.textSecondary,
          ),
          onPressed: () => widget.onToggleRightPanel('lyrics'),
        ),
        IconButton(
          tooltip: 'Queue',
          icon: Icon(
            Icons.queue_music_rounded,
            size: 21,
            color: widget.activeRightPanel == 'queue'
                ? AppColors.electricCyan
                : AppColors.textSecondary,
          ),
          onPressed: () => widget.onToggleRightPanel('queue'),
        ),
        ValueListenableBuilder<double>(
          valueListenable: widget.navController.volumeNotifier,
          builder: (context, vol, _) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: vol == 0 ? 'Unmute (M)' : 'Mute (M)',
                  icon: Icon(
                    vol == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                    size: 20,
                    color: AppColors.textSecondary,
                  ),
                  onPressed: widget.navController.toggleMute,
                ),
                SizedBox(
                  width: 96,
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                      activeTrackColor: AppColors.neonViolet,
                      inactiveTrackColor: Colors.white12,
                      thumbColor: Colors.white,
                    ),
                    child: Slider(
                      value: vol,
                      min: 0.0,
                      max: 1.0,
                      onChanged: widget.navController.setVolume,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        IconButton(
          tooltip: 'Add to Playlist',
          icon: const Icon(Icons.playlist_add_rounded, size: 20, color: AppColors.textSecondary),
          onPressed: () {
            final song = audioHandler.currentSong;
            if (song != null) AddToPlaylistDialog.show(context, song);
          },
        ),
      ],
    );
  }
}
