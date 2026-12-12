import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import '../../domain/models/song.dart';
import '../../services/audio/player_handler.dart';
import '../../services/storage/favorites_manager.dart';
import '../../services/party/party_sync_coordinator.dart';
import '../screens/player/full_player_screen.dart';
import 'artist_picker_sheet.dart';
import 'cover_art_image.dart';
import 'desktop/desktop_shell_scope.dart';
import '../theme/app_theme.dart';

class MiniPlayer extends StatelessWidget {
  final bool? hasBottomNav;

  const MiniPlayer({Key? key, this.hasBottomNav}) : super(key: key);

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

        final needsBottomSafeArea = hasBottomNav == false ||
            (hasBottomNav == null && (ModalRoute.of(context)?.canPop ?? false));
        final bottomPadding = needsBottomSafeArea
            ? (MediaQuery.paddingOf(context).bottom > 0
                ? MediaQuery.paddingOf(context).bottom + 4.0
                : 6.0)
            : 6.0;

        return Padding(
          padding: EdgeInsets.fromLTRB(12.0, 6.0, 12.0, bottomPadding),
          child: GestureDetector(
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
            onHorizontalDragEnd: (details) {
              final velocity = details.primaryVelocity ?? 0.0;
              if (velocity < -250) {
                HapticFeedback.lightImpact();
                audioHandler.skipToNext();
              } else if (velocity > 250) {
                HapticFeedback.lightImpact();
                audioHandler.skipToPrevious();
              }
            },
            child: Container(
              height: 66,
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
                child: Column(
                  children: [
                    // Top Tiny Playback Progress Line
                    StreamBuilder<Duration>(
                      stream: audioHandler.throttledPositionStream,
                      builder: (context, snapshot) {
                        final pos = snapshot.data?.inMilliseconds.toDouble() ?? 0.0;
                        final total = audioHandler.player.duration?.inMilliseconds.toDouble() ?? 
                            (song.duration > 0 ? song.duration * 1000.0 : 1.0);
                        final fraction = (total > 0) ? (pos / total).clamp(0.0, 1.0) : 0.0;

                        return LinearProgressIndicator(
                          value: fraction,
                          backgroundColor: Colors.transparent,
                          valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFA855F7)),
                          minHeight: 2.5,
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
                                  Text(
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
                            ValueListenableBuilder<List<Song>>(
                              valueListenable: FavoritesManager.favoritesNotifier,
                              builder: (context, _, __) {
                                final isFav = FavoritesManager.isFavorite(song.id);
                                final isCompact = AppDimensions.isCompact(context);
                                return IconButton(
                                  visualDensity: isCompact ? VisualDensity.compact : VisualDensity.standard,
                                  padding: isCompact ? EdgeInsets.zero : const EdgeInsets.all(8.0),
                                  icon: Icon(
                                    isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                                    size: isCompact ? 20 : 22,
                                    color: isFav ? const Color(0xFFEC4899) : Colors.white60,
                                  ),
                                  onPressed: () {
                                    HapticFeedback.lightImpact();
                                    FavoritesManager.toggleFavorite(song);
                                  },
                                );
                              },
                            ),

                            // Play / Pause
                            StreamBuilder<PlayerState>(
                              stream: audioHandler.player.playerStateStream,
                              builder: (context, snapshot) {
                                final state = snapshot.data;
                                final playing = state?.playing ?? false;
                                final processing = state?.processingState;
                                final isCompact = AppDimensions.isCompact(context);

                                if (processing == ProcessingState.loading || processing == ProcessingState.buffering) {
                                  return Padding(
                                    padding: EdgeInsets.all(isCompact ? 6.0 : 12.0),
                                    child: SizedBox(
                                      width: isCompact ? 18 : 20,
                                      height: isCompact ? 18 : 20,
                                      child: const CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFA855F7)),
                                    ),
                                  );
                                }

                                return IconButton(
                                  visualDensity: isCompact ? VisualDensity.compact : VisualDensity.standard,
                                  padding: isCompact ? EdgeInsets.zero : const EdgeInsets.all(8.0),
                                  icon: Icon(
                                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                    color: Colors.white,
                                    size: isCompact ? 26 : 28,
                                  ),
                                  onPressed: () {
                                    HapticFeedback.lightImpact();
                                    if (playing) {
                                      audioHandler.pause();
                                    } else {
                                      audioHandler.play();
                                    }
                                  },
                                );
                              },
                            ),

                            // Next
                            IconButton(
                              visualDensity: AppDimensions.isCompact(context) ? VisualDensity.compact : VisualDensity.standard,
                              padding: AppDimensions.isCompact(context) ? EdgeInsets.zero : const EdgeInsets.all(8.0),
                              icon: Icon(
                                Icons.skip_next_rounded,
                                color: Colors.white70,
                                size: AppDimensions.isCompact(context) ? 24 : 26,
                              ),
                              onPressed: () {
                                HapticFeedback.lightImpact();
                                audioHandler.skipToNext();
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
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
