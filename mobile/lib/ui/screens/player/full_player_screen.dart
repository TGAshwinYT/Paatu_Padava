import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../widgets/player/player_controls.dart';
import '../../widgets/player/player_scrubber.dart';
import '../../widgets/player/player_gesture_detector.dart';
import '../../widgets/player/full_player_header.dart';
import '../../widgets/player/full_player_track_meta.dart';
import '../../widgets/player/full_player_queue_pill.dart';
import 'lyrics_screen.dart';
import '../../widgets/cover_art_image.dart';
import '../../widgets/fluid_mesh_gradient.dart';
import '../../widgets/player/sleep_timer_sheet.dart';
import '../../../services/audio/device_connect_coordinator.dart';
import '../../widgets/player/device_connect_sheet.dart';
import '../../../services/storage/playlist_manager.dart';
import '../library/playlist_screen.dart';
import '../album_screen.dart';
import '../library/remote_playlist_screen.dart';
import '../library/liked_songs_screen.dart';
import '../../widgets/desktop/desktop_nav_controller.dart';
import '../../theme/app_theme.dart';

class FullPlayerScreen extends StatefulWidget {
  final DesktopNavController? desktopNavController;
  const FullPlayerScreen({Key? key, this.desktopNavController}) : super(key: key);

  @override
  State<FullPlayerScreen> createState() => _FullPlayerScreenState();
}

class _FullPlayerScreenState extends State<FullPlayerScreen>
    with SingleTickerProviderStateMixin {
  // Double-tap heart/unheart animation overlay
  late final AnimationController _heartAnimController;
  late final Animation<double> _heartScaleAnimation;
  late final Animation<double> _heartOpacityAnimation;
  bool _showHeartOverlay = false;
  bool _lastHeartWasLiked = true;
  Timer? _heartDismissTimer;

  @override
  void initState() {
    super.initState();
    _heartAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    _heartScaleAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.3, end: 1.25)
            .chain(CurveTween(curve: Curves.easeOutBack)),
        weight: 40,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.25, end: 1.0)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 60,
      ),
    ]).animate(_heartAnimController);

    _heartOpacityAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.0, end: 1.0)
            .chain(CurveTween(curve: Curves.easeIn)),
        weight: 20,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.0, end: 1.0),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.0, end: 0.0)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 30,
      ),
    ]).animate(_heartAnimController);
  }

  @override
  void dispose() {
    _heartDismissTimer?.cancel();
    _heartAnimController.dispose();
    super.dispose();
  }

  Future<void> _handleArtworkDoubleTap(Song song) async {
    HapticFeedback.lightImpact();
    final isLiked = await FavoritesManager.toggleFavorite(song);

    if (mounted) {
      _heartDismissTimer?.cancel();
      setState(() {
        _lastHeartWasLiked = isLiked;
        _showHeartOverlay = true;
      });
      _heartAnimController.forward(from: 0.0);

      _heartDismissTimer = Timer(const Duration(milliseconds: 700), () {
        if (mounted) {
          setState(() {
            _showHeartOverlay = false;
          });
        }
      });
    }
  }

  void _showSleepTimerSheet() {
    SleepTimerSheet.show(context);
  }

  void _openDestination(BuildContext context, WidgetBuilder builder) {
    final nav = widget.desktopNavController;
    if (nav != null) {
      Navigator.of(context).pop();
      nav.pushRoute(builder);
      return;
    }
    Navigator.push(context, MaterialPageRoute(builder: builder));
  }

  void _navigateToCurrentContext(BuildContext context, PlaybackContext? ctx, Song song) {
    if (ctx == null) {
      if (song.album.isNotEmpty && !song.album.toLowerCase().contains('unknown')) {
        _openDestination(
          context,
          (_) => AlbumScreen(
            albumId: '',
            albumTitle: song.album,
            imageUrl: song.coverUrl,
          ),
        );
      }
      return;
    }

    if (ctx.type == 'playlist') {
      final plList = PlaylistManager.playlistsNotifier.value;
      final found = plList.where((p) => p.id == ctx.id);
      if (found.isNotEmpty) {
        _openDestination(context, (_) => PlaylistScreen(playlistId: ctx.id));
      } else {
        _openDestination(
          context,
          (_) => RemotePlaylistScreen(
            playlistId: ctx.id,
            playlistTitle: ctx.title,
            imageUrl: ctx.coverUrl ?? song.coverUrl,
          ),
        );
      }
    } else if (ctx.type == 'album') {
      _openDestination(
        context,
        (_) => AlbumScreen(
          albumId: ctx.id,
          albumTitle: ctx.title,
          imageUrl: ctx.coverUrl ?? song.coverUrl,
        ),
      );
    } else if (ctx.type == 'liked') {
      _openDestination(context, (_) => const LikedSongsScreen());
    } else if (ctx.type == 'mix') {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Song?>(
      valueListenable: audioHandler.currentSongNotifier,
      builder: (context, fallbackSong, _) {
        final song = fallbackSong ?? audioHandler.currentSong;
        if (song == null) {
          return const Scaffold(
            backgroundColor: Color(0xFF0D0B14),
            body: Center(
              child: Text('No song playing', style: TextStyle(color: Colors.white70)),
            ),
          );
        }

        return PopScope(
          canPop: true,
          child: Scaffold(
            backgroundColor: const Color(0xFF0D0B14),
            body: Stack(
              fit: StackFit.expand,
              children: [
                // 1. Background Mesh: Isolated in RepaintBoundary and paused when playback stops
                StreamBuilder<bool>(
                  stream: audioHandler.playerFacade.playingStream,
                  initialData: audioHandler.player.playing,
                  builder: (context, snapshot) {
                    final isPlaying = snapshot.data ?? false;
                    return RepaintBoundary(
                      child: FluidMeshGradient(
                        imageUrl: song.coverUrl,
                        animate: isPlaying,
                      ),
                    );
                  },
                ),

                // 2. Main Foreground UI
                SafeArea(
                  child: Column(
                    children: [
                      FullPlayerHeader(
                        song: song,
                        onSleepTimerTap: _showSleepTimerSheet,
                        onContextTap: (ctx) => _navigateToCurrentContext(context, ctx, song),
                      ),

                    // Body
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: AppDimensions.isCompact(context) ? 14.0 : 24.0,
                        ),
                        child: LayoutBuilder(
                          builder: (context, bodyConstraints) {
                            final isShort = bodyConstraints.maxHeight < 560 || AppDimensions.isShortScreen(context);
                            return Column(
                              mainAxisAlignment: isShort ? MainAxisAlignment.spaceBetween : MainAxisAlignment.spaceEvenly,
                              children: [
                                if (!isShort) ...[
                                  // Song / Lyrics Selector Pill
                                  Container(
                                    height: 36,
                                    padding: const EdgeInsets.symmetric(horizontal: 4),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF1A152B),
                                      borderRadius: BorderRadius.circular(18),
                                      border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        // Song / Cover mode
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFA855F7),
                                            borderRadius: BorderRadius.circular(16),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: const [
                                              Icon(
                                                Icons.music_note_rounded,
                                                size: 13,
                                                color: Colors.white,
                                              ),
                                              SizedBox(width: 4),
                                              Text(
                                                'Song',
                                                style: TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        // Fullscreen Lyrics
                                        GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () {
                                            HapticFeedback.selectionClick();
                                            LyricsScreen.open(context, song: song);
                                          },
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                            decoration: BoxDecoration(
                                              color: Colors.transparent,
                                              borderRadius: BorderRadius.circular(16),
                                            ),
                                            child: const Text(
                                              'Lyrics',
                                              style: TextStyle(
                                                color: Color(0xFF94A3B8),
                                                fontSize: 12,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],

                                // Middle Content: Album Artwork with Double-Tap Heart Interaction
                                Flexible(
                                  child: RepaintBoundary(
                                    child: LayoutBuilder(
                                      builder: (context, constraints) {
                                        final targetSize = AppDimensions.safeArtworkSize(
                                          context,
                                          maxAvailable: constraints.maxHeight,
                                        );
                                        return SizedBox(
                                          height: targetSize,
                                          child: PlayerGestureDetector(
                                            onDoubleTap: () => _handleArtworkDoubleTap(song),
                                            onCollapse: () => Navigator.of(context).pop(),
                                            child: _buildArtworkView(song, targetSize),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ),

                            FullPlayerTrackMeta(song: song),

                            // Seek Bar & Timers (isolated scrubber with internal isDragging gate)
                            PlayerScrubber(song: song),

                            // Active Remote Casting Indicator Banner
                            ValueListenableBuilder<ConnectedDevice>(
                              valueListenable: DeviceConnectCoordinator.instance.currentDeviceNotifier,
                              builder: (context, device, _) {
                                if (device.isLocal) return const SizedBox.shrink();
                                return GestureDetector(
                                  onTap: () => DeviceConnectSheet.show(context),
                                  child: Container(
                                    margin: const EdgeInsets.symmetric(vertical: 4),
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF10B981).withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(color: const Color(0xFF10B981).withValues(alpha: 0.35)),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.speaker_rounded, size: 14, color: Color(0xFF10B981)),
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                          'Listening on ${device.name}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Color(0xFF10B981),
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),

                            // Main Controls: Smart Shuffle, Prev, Play/Pause, Next, Repeat
                            const RepaintBoundary(
                              child: PlayerControls(),
                            ),

                            FullPlayerQueuePill(maxWidth: bodyConstraints.maxWidth),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildArtworkView(Song song, [double? size]) {
    final double artSize = size ?? (MediaQuery.sizeOf(context).width * 0.78).clamp(180.0, 340.0);
    return Center(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: () => _handleArtworkDoubleTap(song),
        child: Container(
          width: artSize,
          height: artSize,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFA855F7).withValues(alpha: 0.35),
                blurRadius: 36,
                offset: const Offset(0, 16),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: Stack(
              fit: StackFit.expand,
              children: [
                CoverArtImage(
                  song: song,
                  borderRadius: BorderRadius.circular(28),
                  memCacheWidth: 800,
                  memCacheHeight: 800,
                  errorWidget: _defaultCover(),
                ),
                if (_showHeartOverlay)
                  Center(
                    child: AnimatedBuilder(
                      animation: _heartAnimController,
                      builder: (context, child) {
                        return Opacity(
                          opacity: _heartOpacityAnimation.value.clamp(0.0, 1.0),
                          child: Transform.scale(
                            scale: _heartScaleAnimation.value,
                            child: Container(
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.black.withValues(alpha: 0.45),
                              ),
                              child: Icon(
                                _lastHeartWasLiked
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                                color: _lastHeartWasLiked
                                    ? const Color(0xFFEC4899)
                                    : Colors.white,
                                size: 84,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }



  Widget _defaultCover() {
    return Container(
      color: const Color(0xFF1E293B),
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Image.asset('assets/logo.png', width: 90, height: 90, fit: BoxFit.cover),
        ),
      ),
    );
  }
}
