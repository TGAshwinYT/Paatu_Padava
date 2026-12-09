import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/audio/sleep_timer_service.dart';
import '../../theme/app_theme.dart';
import 'player_utilities_sheet.dart';

/// Top bar for [FullPlayerScreen] showing dismiss, playback context, sleep timer pill, and options.
class FullPlayerHeader extends StatelessWidget {
  final Song song;
  final VoidCallback onSleepTimerTap;
  final void Function(PlaybackContext? ctx) onContextTap;

  const FullPlayerHeader({
    super.key,
    required this.song,
    required this.onSleepTimerTap,
    required this.onContextTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: AppDimensions.screenPadding(context),
        vertical: AppDimensions.isShortScreen(context) ? 4.0 : 8.0,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            visualDensity: AppDimensions.isCompact(context) ? VisualDensity.compact : VisualDensity.standard,
            icon: Icon(
              Icons.keyboard_arrow_down_rounded,
              size: AppDimensions.isCompact(context) ? 28 : 34,
              color: Colors.white,
            ),
            onPressed: () => Navigator.of(context).pop(),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8.0),
              child: ValueListenableBuilder<PlaybackContext?>(
                valueListenable: audioHandler.currentContextNotifier,
                builder: (context, playbackContext, _) {
                  final typeName = playbackContext?.type.toUpperCase() ??
                      (song.album.isNotEmpty && !song.album.toLowerCase().contains('unknown')
                          ? 'ALBUM'
                          : 'NOW PLAYING');
                  final title = playbackContext?.title ??
                      (song.album.isNotEmpty && !song.album.toLowerCase().contains('unknown')
                          ? song.album
                          : 'Paatu Padava');

                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onContextTap(playbackContext),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'PLAYING FROM $typeName',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.45),
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 1.2,
                              ),
                            ),
                            const SizedBox(width: 3),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 13,
                              color: Colors.white.withValues(alpha: 0.45),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListenableBuilder(
                listenable: SleepTimerService.instance,
                builder: (context, _) {
                  final timer = SleepTimerService.instance;
                  if (!timer.isActive) return const SizedBox.shrink();
                  return GestureDetector(
                    onTap: onSleepTimerTap,
                    child: Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xFF6366F1).withValues(alpha: 0.25),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: const Color(0xFF6366F1).withValues(alpha: 0.5),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.bedtime_rounded, size: 11, color: Color(0xFF818CF8)),
                          const SizedBox(width: 3),
                          Text(
                            timer.formattedRemainingShort,
                            style: const TextStyle(
                              color: Color(0xFF818CF8),
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              IconButton(
                visualDensity: AppDimensions.isCompact(context) ? VisualDensity.compact : VisualDensity.standard,
                padding: AppDimensions.isCompact(context) ? const EdgeInsets.all(4.0) : const EdgeInsets.all(8.0),
                icon: const Icon(Icons.more_vert_rounded, color: Colors.white, size: 24),
                tooltip: 'Player Options',
                onPressed: () => PlayerUtilitiesSheet.show(context, song: song),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
