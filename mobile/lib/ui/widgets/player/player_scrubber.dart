import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/smart_cache_service.dart';
import '../../../services/storage/download_manager.dart';

/// Standalone playback scrubber widget that isolates seek bar re-renders
/// from the parent player screen. Prevents UI churn by gating stream updates
/// behind an internal `_isDragging` flag during interactive scrubbing.
///
/// Shows THREE layers on the track, like Spotify / YouTube Music:
///   1. played part      (bright indigo, up to the thumb)
///   2. buffered part    (translucent white, from the thumb to how much audio is
///                        already downloaded) <- Slider.secondaryTrackValue
///   3. not yet loaded   (dark)
class PlayerScrubber extends StatefulWidget {
  final Song song;

  const PlayerScrubber({
    Key? key,
    required this.song,
  }) : super(key: key);

  /// mm:ss, or h:mm:ss when the track is an hour or longer (the old formatter
  /// showed "00:xx" for anything past 59:59 because of `minutes.remainder(60)`).
  static String formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = duration.inHours;
    final minutes = twoDigits(duration.inMinutes.remainder(60));
    final seconds = twoDigits(duration.inSeconds.remainder(60));
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  /// Resolves the scrubber's total duration without leaking the previous song's
  /// `player.duration` before the new track's `MediaItem` is loaded.
  static Duration resolveTotalDuration({
    required Song song,
    required Duration? playerDuration,
    required String? activeMediaId,
    required ProcessingState processingState,
  }) {
    if (playerDuration != null &&
        playerDuration > Duration.zero &&
        activeMediaId == song.id &&
        processingState != ProcessingState.idle) {
      return playerDuration;
    }
    return Duration(seconds: song.duration);
  }

  @override
  State<PlayerScrubber> createState() => _PlayerScrubberState();
}

class _PlayerScrubberState extends State<PlayerScrubber> {
  bool _isDragging = false;
  double _dragPositionMs = 0.0;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: StreamBuilder<Duration>(
        stream: audioHandler.throttledPositionStream,
        builder: (context, snapshot) {
          final activeMediaId = audioHandler.mediaItem.value?.id;
          final isSameTrack = activeMediaId == null || activeMediaId == widget.song.id;
          final position = isSameTrack ? (snapshot.data ?? Duration.zero) : Duration.zero;
          final totalDuration = PlayerScrubber.resolveTotalDuration(
            song: widget.song,
            playerDuration: audioHandler.player.duration,
            activeMediaId: activeMediaId,
            processingState: audioHandler.player.processingState,
          );
          final posMs = position.inMilliseconds.toDouble();
          final totalMs = totalDuration.inMilliseconds.toDouble();
          final maxVal = (totalMs > posMs && totalMs > 0) ? totalMs : (posMs + 1);

          final displayedMs = _isDragging ? _dragPositionMs : posMs;
          final displayedPosition =
              _isDragging ? Duration(milliseconds: _dragPositionMs.toInt()) : position;

          return StreamBuilder<Duration>(
            stream: audioHandler.playerFacade.bufferedPositionStream,
            initialData: audioHandler.player.bufferedPosition,
            builder: (context, bufSnap) {
              final isDownloaded = widget.song.isDownloaded ||
                  widget.song.source == 'offline' ||
                  widget.song.localFilePath != null ||
                  DownloadManager.isDownloaded(widget.song.id) ||
                  SmartCacheService.instance.isCached(widget.song.id);
              final bufferedMs = isDownloaded
                  ? maxVal
                  : (bufSnap.data ?? Duration.zero).inMilliseconds.toDouble();
              // Never draw buffered behind the playhead, never beyond the end.
              final bufferedClamped = bufferedMs.clamp(displayedMs.clamp(0.0, maxVal), maxVal);

              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                      trackHeight: 4,
                      activeTrackColor: const Color(0xFFA855F7),
                      secondaryActiveTrackColor: Colors.white38, // "downloaded" segment
                      inactiveTrackColor: const Color(0xFF1E293B),
                      thumbColor: Colors.white,
                    ),
                    child: Slider(
                      min: 0,
                      max: maxVal,
                      value: displayedMs.clamp(0.0, maxVal),
                      secondaryTrackValue: bufferedClamped.toDouble(),
                      onChangeStart: (val) {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _isDragging = true;
                          _dragPositionMs = val;
                        });
                      },
                      onChanged: (val) {
                        setState(() {
                          _dragPositionMs = val;
                        });
                      },
                      onChangeEnd: (val) {
                        HapticFeedback.lightImpact();
                        setState(() {
                          _isDragging = false;
                        });
                        audioHandler.seek(Duration(milliseconds: val.toInt()));
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          PlayerScrubber.formatDuration(displayedPosition),
                          style: const TextStyle(color: Color(0xFF64748B), fontSize: 12),
                        ),
                        Text(
                          PlayerScrubber.formatDuration(totalDuration),
                          style: const TextStyle(color: Color(0xFF64748B), fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
