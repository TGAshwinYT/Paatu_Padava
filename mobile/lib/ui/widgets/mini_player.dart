import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../domain/models/song.dart';
import '../../services/audio/player_handler.dart';
import '../../services/party/party_sync_coordinator.dart';
import '../screens/player/full_player_screen.dart';
import 'artist_picker_sheet.dart';
import 'cover_art_image.dart';
import 'desktop/desktop_shell_scope.dart';
import 'player/mini_player_actions.dart';
import 'player/mini_player_backdrop.dart';
import 'player/mini_player_wave.dart';
import 'player/player_scrubber.dart';
import '../theme/app_theme.dart';

class MiniPlayer extends StatefulWidget {
  final bool? hasBottomNav;

  const MiniPlayer({Key? key, this.hasBottomNav}) : super(key: key);

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer>
    with SingleTickerProviderStateMixin {
  static const double _dragScale = 0.85;
  static const double _swipeVelocityThreshold = 600.0;

  final ValueNotifier<double> _dragOffset = ValueNotifier<double>(0.0);
  late final AnimationController _snapController;
  late final CurvedAnimation _snapCurve;
  double _snapStartOffset = 0.0;
  double _gestureDisplacement = 0.0;

  @override
  void initState() {
    super.initState();
    _snapController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _snapCurve = CurvedAnimation(
      parent: _snapController,
      curve: Curves.easeOutCubic,
    );
    _snapCurve.addListener(_onSnapTick);
  }

  void _onSnapTick() {
    _dragOffset.value =
        lerpDouble(_snapStartOffset, 0.0, _snapCurve.value) ?? 0.0;
  }

  void _animateSnapBack() {
    _snapStartOffset = _dragOffset.value;
    if (_snapStartOffset == 0.0) return;
    _snapController.forward(from: 0.0);
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (_snapController.isAnimating) {
      _snapController.stop();
    }
    _gestureDisplacement = 0.0;
  }

  void _handleHorizontalDragUpdate(
    DragUpdateDetails details,
    double maxDragOffset,
  ) {
    final scaledDelta = details.delta.dx * _dragScale;
    _gestureDisplacement += scaledDelta;
    _dragOffset.value =
        (_dragOffset.value + scaledDelta).clamp(-maxDragOffset, maxDragOffset);
  }

  void _handleHorizontalDragEnd(
    DragEndDetails details,
    double swipeThreshold,
  ) {
    final velocity = details.primaryVelocity ?? 0.0;
    final displacement = _gestureDisplacement;
    if (velocity.abs() > _swipeVelocityThreshold) {
      HapticFeedback.mediumImpact();
      if (velocity < 0) {
        audioHandler.skipToNext();
      } else {
        audioHandler.skipToPrevious(forcePreviousTrack: true);
      }
    } else if (displacement < -swipeThreshold) {
      HapticFeedback.mediumImpact();
      audioHandler.skipToNext();
    } else if (displacement > swipeThreshold) {
      HapticFeedback.mediumImpact();
      audioHandler.skipToPrevious(forcePreviousTrack: true);
    }
    _gestureDisplacement = 0.0;
    _animateSnapBack();
  }

  @override
  void dispose() {
    _snapCurve.removeListener(_onSnapTick);
    _snapCurve.dispose();
    _snapController.dispose();
    _dragOffset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!isAudioHandlerInitialized || DesktopShellScope.maybeOf(context) != null) {
      return const SizedBox.shrink();
    }

    return ValueListenableBuilder<Song?>(
      valueListenable: audioHandler.currentSongNotifier,
      builder: (context, song, _) {
        if (song == null) {
          return const SizedBox.shrink();
        }

        final isCompactHeight = AppDimensions.isCompactHeight(context);
        final needsBottomSafeArea = widget.hasBottomNav == false ||
            (widget.hasBottomNav == null && (ModalRoute.of(context)?.canPop ?? false));
        final bottomSafe = MediaQuery.paddingOf(context).bottom;
        final bottomPadding = needsBottomSafeArea
            ? (bottomSafe > 0
                ? bottomSafe + (isCompactHeight ? 2.0 : 4.0)
                : (isCompactHeight ? 4.0 : 6.0))
            : (isCompactHeight ? 4.0 : 6.0);

        return Padding(
          padding: EdgeInsets.fromLTRB(
            12.0,
            isCompactHeight ? 2.0 : 6.0,
            12.0,
            bottomPadding,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final cardWidth = constraints.hasBoundedWidth
                  ? constraints.maxWidth
                  : (MediaQuery.sizeOf(context).width - 24.0).clamp(200.0, 900.0);
              final swipeThreshold = (cardWidth * 0.22).clamp(64.0, 110.0);
              final maxDragOffset = (cardWidth * 0.45).clamp(110.0, 220.0);

              return GestureDetector(
                onTap: () {
                  Navigator.of(context, rootNavigator: true).push(
                    PageRouteBuilder(
                      pageBuilder: (context, anim1, anim2) => const FullPlayerScreen(),
                      transitionsBuilder: (context, anim1, anim2, child) {
                        const begin = Offset(0.0, 1.0);
                        const end = Offset.zero;
                        const curve = Curves.easeOutCubic;
                        var tween = Tween(begin: begin, end: end).chain(CurveTween(curve: curve));
                        return SlideTransition(position: anim1.drive(tween), child: child);
                      },
                    ),
                  );
                },
                onHorizontalDragStart: _handleHorizontalDragStart,
                onHorizontalDragUpdate: (details) =>
                    _handleHorizontalDragUpdate(details, maxDragOffset),
                onHorizontalDragEnd: (details) =>
                    _handleHorizontalDragEnd(details, swipeThreshold),
                onHorizontalDragCancel: _animateSnapBack,
                child: ValueListenableBuilder<double>(
              valueListenable: _dragOffset,
              builder: (context, offset, child) {
                return Transform.translate(
                  key: const ValueKey('mini_player_swipe_transform'),
                  offset: Offset(offset, 0),
                  child: child,
                );
              },
              child: Container(
              height: isCompactHeight
                  ? (MediaQuery.textScalerOf(context).scale(14) > 16 ? 66 : 60)
                  : 66,
              decoration: BoxDecoration(
                color: const Color(0xFF1A152B).withValues(alpha: 0.96),
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.4),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  ),
                ],
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.08),
                  width: 1,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: MiniPlayerBackdrop(song: song),
                    ),
                    Column(
                      children: [
                    // Top Tiny Playback Progress Line
                    StreamBuilder<Duration>(
                      stream: audioHandler.throttledPositionStream,
                      builder: (context, snapshot) {
                        final activeMediaId = audioHandler.mediaItem.value?.id;
                        final isSameTrack = activeMediaId == null || activeMediaId == song.id;
                        final pos = isSameTrack
                            ? (snapshot.data?.inMilliseconds.toDouble() ?? 0.0)
                            : 0.0;
                        final totalDur = PlayerScrubber.resolveTotalDuration(
                          song: song,
                          playerDuration: audioHandler.player.duration,
                          activeMediaId: activeMediaId,
                          processingState: audioHandler.player.processingState,
                        );
                        final total = totalDur.inMilliseconds > 0
                            ? totalDur.inMilliseconds.toDouble()
                            : 1.0;
                        final fraction = (total > 0) ? (pos / total).clamp(0.0, 1.0) : 0.0;

                        return _AnimatedMiniProgressBar(
                          targetFraction: fraction,
                        );
                      },
                    ),

                    // Main Row
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: AppDimensions.isCompact(context) ? 8.0 : 12.0),
                        child: Row(
                          children: [
                            // Thumbnail
                            ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: SizedBox(
                                width: AppDimensions.isCompact(context) ? 40 : 44,
                                height: AppDimensions.isCompact(context) ? 40 : 44,
                                child: CoverArtImage(
                                  song: song,
                                  width: AppDimensions.isCompact(context) ? 40 : 44,
                                  height: AppDimensions.isCompact(context) ? 40 : 44,
                                  borderRadius: BorderRadius.circular(10),
                                  memCacheWidth: AppDimensions.memCachePhysical(context, AppDimensions.isCompact(context) ? 40 : 44),
                                  memCacheHeight: AppDimensions.memCachePhysical(context, AppDimensions.isCompact(context) ? 40 : 44),
                                  errorWidget: _coverFallback(),
                                ),
                              ),
                            ),
                            SizedBox(width: AppDimensions.isCompact(context) ? 8 : 12),

                            // Song Title & Artist
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  StreamBuilder<bool>(
                                    stream: audioHandler.playbackState
                                        .map((s) => s.playing)
                                        .distinct(),
                                    initialData: audioHandler.playbackState.value.playing,
                                    builder: (context, playingSnap) {
                                      final isPlaying = playingSnap.data ?? false;
                                      return Row(
                                        children: [
                                          MiniPlayerWave(isPlaying: isPlaying),
                                          Expanded(
                                            child: Text(
                                              song.title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              textHeightBehavior: AppTheme.defaultTextHeightBehavior,
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: AppDimensions.isCompact(context) ? 13 : 14,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ],
                                      );
                                    },
                                  ),
                                  const SizedBox(height: 2),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => ArtistPickerSheet.show(context, song: song),
                                    child: Text(
                                      song.artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textHeightBehavior: AppTheme.defaultTextHeightBehavior,
                                      style: TextStyle(
                                        color: const Color(0xFF94A3B8),
                                        fontSize: AppDimensions.isCompact(context) ? 11 : 12,
                                      ),
                                    ),
                                  ),
                                  ValueListenableBuilder<PartyRole>(
                                    valueListenable: PartySyncCoordinator.roleNotifier,
                                    builder: (context, role, _) {
                                      if (role != PartyRole.joiner) {
                                        return const SizedBox.shrink();
                                      }
                                      return Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF06B6D4).withValues(alpha: 0.2),
                                                borderRadius: BorderRadius.circular(4),
                                                border: Border.all(color: const Color(0xFF06B6D4).withValues(alpha: 0.5), width: 0.8),
                                              ),
                                              child: const Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(Icons.speaker_group_rounded, size: 10, color: Color(0xFF06B6D4)),
                                                  SizedBox(width: 3),
                                                  Text(
                                                    'Party Speaker',
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(color: Color(0xFF06B6D4), fontSize: 9.5, fontWeight: FontWeight.bold),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),

                            // Favorite Button
                            MiniPlayerActions(
                              song: song,
                              audioHandler: audioHandler,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                  ],
                ),
              ),
            ),
            ),
          );
            },
          ),
        );
      },
    );
  }

  Widget _coverFallback() {
    return Container(
      color: const Color(0xFF1E293B),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.asset('assets/logo.png', fit: BoxFit.cover),
      ),
    );
  }
}

class _AnimatedMiniProgressBar extends StatelessWidget {
  final double targetFraction;

  const _AnimatedMiniProgressBar({required this.targetFraction});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      key: const ValueKey('mini_player_progress_tween'),
      tween: Tween<double>(end: targetFraction.clamp(0.0, 1.0)),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      builder: (context, value, _) {
        return LinearProgressIndicator(
          value: value,
          backgroundColor: Colors.transparent,
          valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFA855F7)),
          minHeight: 2.5,
        );
      },
    );
  }
}
