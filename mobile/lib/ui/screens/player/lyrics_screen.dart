import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../domain/models/lyrics_state.dart';
import '../../../services/network/lyrics_client.dart';
import '../../widgets/lyrics/bgm_pulse_indicator.dart';
import '../../widgets/lyrics/karaoke_line_text.dart';
import '../../widgets/lyrics/karaoke_vocal_slider.dart';
import '../../widgets/lyrics/lyrics_playback_bar.dart';
import '../../widgets/lyrics/sync_to_lyric_pill.dart';
import '../../widgets/lyrics/wrong_lyrics_sheet.dart';
import '../../widgets/lyrics/lyrics_top_bar.dart';
import '../../widgets/lyrics/lyrics_sync_adjuster_bar.dart';
import '../../widgets/lyrics/lyrics_artwork_background.dart';
import '../../widgets/lyrics/lyrics_empty_states.dart';
import '../../theme/app_dimensions.dart';

/// Full-screen BloomeeTunes-style synchronized lyrics page with real-time
/// floating offset synchronization pill and glassmorphic bottom controls.
class LyricsScreen extends StatefulWidget {
  final Song? initialSong;

  const LyricsScreen({super.key, this.initialSong});

  static Future<void> open(BuildContext context, {Song? song}) {
    return Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (context, animation, secondaryAnimation) => LyricsScreen(initialSong: song),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          const begin = Offset(0.0, 1.0);
          const end = Offset.zero;
          const curve = Curves.easeOutCubic;
          final tween = Tween(begin: begin, end: end).chain(CurveTween(curve: curve));
          return SlideTransition(position: animation.drive(tween), child: child);
        },
      ),
    );
  }

  @override
  State<LyricsScreen> createState() => _LyricsScreenState();
}

class _LyricsScreenState extends State<LyricsScreen> {
  final ScrollController _scrollController = ScrollController();
  final List<LyricLine> _lines = [];
  final ValueNotifier<int> _activeIndexNotifier = ValueNotifier<int>(-1);
  final ValueNotifier<Duration> _activePositionNotifier = ValueNotifier<Duration>(Duration.zero);

  StreamSubscription<Duration>? _posSub;

  int _activeIndex = -1;
  bool _isUserScrolling = false;
  bool _isPlaying = false;
  bool _isLrc = false;
  final GlobalKey _activeLineKey = GlobalKey();
  bool _isFullscreen = false;
  bool _showSyncAdjuster = false;
  Duration _currentAudioPosition = Duration.zero;
  StreamSubscription<bool>? _playingSub;

  @override
  void initState() {
    super.initState();
    _parseLyrics(audioHandler.currentLyricsNotifier.value);

    // Listen to reactive lyrics updates
    audioHandler.currentSongNotifier.addListener(_onSongChanged);
    audioHandler.currentLyricsNotifier.addListener(_onLyricsChanged);
    audioHandler.lyricsStateNotifier.addListener(_onLyricsChanged);
    audioHandler.lyricsOffsetMsNotifier.addListener(_onOffsetChanged);
    audioHandler.isKaraokeModeNotifier.addListener(_onKaraokeChanged);

    // Subscribe to position stream with effective offset calculation
    _subscribePosition();

    // Ensure immediate synchronized jump to the active playing line when opening
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _updateActiveIndexForPosition(audioHandler.player.position, immediate: true);
    });
  }

  @override
  void dispose() {
    _playingSub?.cancel();
    _posSub?.cancel();
    _scrollController.dispose();
    _activeIndexNotifier.dispose();
    _activePositionNotifier.dispose();
    audioHandler.currentSongNotifier.removeListener(_onSongChanged);
    audioHandler.currentLyricsNotifier.removeListener(_onLyricsChanged);
    audioHandler.lyricsStateNotifier.removeListener(_onLyricsChanged);
    audioHandler.lyricsOffsetMsNotifier.removeListener(_onOffsetChanged);
    audioHandler.isKaraokeModeNotifier.removeListener(_onKaraokeChanged);
    super.dispose();
  }

  void _onSongChanged() {
    if (!mounted) return;
    if (_isUserScrolling) {
      setState(() => _isUserScrolling = false);
    } else {
      _isUserScrolling = false;
    }
  }

  void _onKaraokeChanged() {
    if (mounted) setState(() {});
  }

  void _onOffsetChanged() {
    if (mounted) {
      _updateActiveIndexForPosition(audioHandler.player.position, immediate: true);
    }
  }

  void _onLyricsChanged() {
    if (mounted) {
      setState(() {
        _parseLyrics(audioHandler.currentLyricsNotifier.value);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _updateActiveIndexForPosition(audioHandler.player.position, immediate: true);
      });
    }
  }

  void _parseLyrics(String? rawLyrics) {
    _lines.clear();

    if (rawLyrics == null || rawLyrics.trim().isEmpty) {
      _isLrc = false;
      return;
    }

    final curSong = widget.initialSong ?? audioHandler.currentSong;
    final durSec = audioHandler.player.duration?.inSeconds ?? (curSong?.duration ?? 180);

    String effectiveLyrics = rawLyrics;
    if (!LyricsClient.isLrc(effectiveLyrics)) {
      effectiveLyrics = LyricsClient.plainLyricsToAutoTimedLrc(effectiveLyrics, durSec);
    }

    final parsed = LyricsClient.parseLrc(effectiveLyrics, durationSeconds: durSec);
    _lines.addAll(parsed);
    _isLrc = _lines.isNotEmpty;

    if (_lines.isNotEmpty) {
      final offsetMs = audioHandler.lyricsOffsetMsNotifier.value;
      final effectivePosition = audioHandler.player.position + Duration(milliseconds: 180 + offsetMs);
      _activeIndex = _findActiveLineIndex(effectivePosition);
      _activeIndexNotifier.value = _activeIndex;
    }
  }

  void _subscribePosition() {
    _posSub?.cancel();
    _posSub = audioHandler.lyricsPositionStream.listen((currentPos) {
      if (!mounted || !_isLrc || _lines.isEmpty) return;
      _updateActiveIndexForPosition(currentPos);
    });

    // Pause/resume position listener based on playback state to eliminate background battery drain
    _playingSub?.cancel();
    _isPlaying = audioHandler.player.playing;
    _playingSub = audioHandler.playerFacade.playingStream.listen((isPlaying) {
      if (!mounted) return;
      if (_isPlaying != isPlaying) {
        setState(() => _isPlaying = isPlaying);
      }
      if (isPlaying) {
        if (_posSub?.isPaused == true) {
          _posSub?.resume();
        }
      } else {
        if (_posSub != null && !_posSub!.isPaused) {
          _posSub?.pause();
        }
      }
    });
  }

  /// Evaluates active lines using binary search against adjusted timestamps
  /// to eliminate progressive drift and O(N) evaluation stalls.
  int _findActiveLineIndex(Duration effectivePosition) {
    if (_lines.isEmpty) return 0;
    final effectiveMs = effectivePosition.inMilliseconds;
    int low = 0;
    int high = _lines.length - 1;
    int idx = 0;

    while (low <= high) {
      final mid = (low + high) >> 1;
      if (_lines[mid].timestamp.inMilliseconds <= effectiveMs) {
        idx = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return idx;
  }

  /// Calculates the active lyric index using binary search:
  /// exact LRC timestamp + 180ms vocal-lead lookahead + user timing offset to eliminate lag.
  void _updateActiveIndexForPosition(Duration currentPosition, {bool immediate = false}) {
    if (!_isLrc || _lines.isEmpty) return;

    _currentAudioPosition = currentPosition;
    _activePositionNotifier.value = currentPosition;
    final offsetMs = audioHandler.lyricsOffsetMsNotifier.value;
    final effectivePosition = currentPosition + Duration(milliseconds: 180 + offsetMs);
    final idx = _findActiveLineIndex(effectivePosition);

    if (idx != _activeIndex || immediate) {
      _activeIndex = idx;
      _activeIndexNotifier.value = idx;
      _scrollToActive(idx, immediate: immediate);
    }
  }

  /// High-performance index-based center-scrolling for active lyric line:
  /// Calculates exact target offset without per-line GlobalKeys or context queries.
  void _scrollToActive(int idx, {bool immediate = false}) {
    if (_isUserScrolling && !immediate) return;
    if (idx < 0 || idx >= _lines.length) return;
    if (!_scrollController.hasClients || !_scrollController.position.hasContentDimensions) return;

    final viewportHeight = _scrollController.position.viewportDimension;
    final topPadding = viewportHeight * 0.38;
    const estimatedLineHeight = 58.0;
    final estimatedOffset = (topPadding + (idx * estimatedLineHeight)) - (viewportHeight * 0.45);
    final maxExtent = _scrollController.position.maxScrollExtent;
    final targetOffset = maxExtent > 0
        ? estimatedOffset.clamp(0.0, maxExtent)
        : math.max(0.0, estimatedOffset);

    if (immediate) {
      _scrollController.jumpTo(targetOffset);
    } else if (_activeLineKey.currentContext != null) {
      Scrollable.ensureVisible(
        _activeLineKey.currentContext!,
        alignment: 0.45,
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollController.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _onUserScrollStart() {
    if (!_isUserScrolling && mounted) {
      setState(() => _isUserScrolling = true);
    }
  }

  void _syncToCurrentLyric() {
    if (mounted && _isUserScrolling) {
      setState(() => _isUserScrolling = false);
    } else {
      _isUserScrolling = false;
    }
    _scrollToActive(_activeIndex, immediate: false);
  }

  /// Seeking on line tap applies exact line timestamp
  void _seekToLine(LyricLine line, int idx) {
    HapticFeedback.lightImpact();
    final clampedSeek = line.timestamp < Duration.zero ? Duration.zero : line.timestamp;

    audioHandler.seek(clampedSeek);
    if (_isUserScrolling && mounted) {
      setState(() => _isUserScrolling = false);
    } else {
      _isUserScrolling = false;
    }
    _scrollToActive(idx);
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: ValueListenableBuilder<Song?>(
        valueListenable: audioHandler.currentSongNotifier,
        builder: (context, song, _) {
          final currentSong = song ?? widget.initialSong;

          return Scaffold(
            extendBodyBehindAppBar: true,
            extendBody: true,
            backgroundColor: const Color(0xFF060B14),
            body: Stack(
              fit: StackFit.expand,
              children: [
                // 1. Dynamic Blurred Fluid Mesh Artwork Background
                Positioned.fill(
                  child: LyricsArtworkBackground(song: currentSong),
                ),

                // 2. Main Synced Lyrics List View
                Positioned.fill(
                  child: _buildLyricsBody(currentSong),
                ),

                // 3. Top Navigation & Action Header (Hidden in Fullscreen)
                if (!_isFullscreen)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: LyricsTopBar(
                      song: currentSong,
                      isLrc: _isLrc,
                      isFullscreen: _isFullscreen,
                      isSyncAdjusterOpen: _showSyncAdjuster,
                      onOpenWrongLyricsPicker: () => WrongLyricsSheet.show(context, currentSong),
                      onToggleFullscreen: () => setState(() => _isFullscreen = !_isFullscreen),
                      onToggleSyncAdjuster: () => setState(() => _showSyncAdjuster = !_showSyncAdjuster),
                      onCollapse: () => Navigator.of(context).pop(),
                    ),
                  ),

                // 4. Dynamic Bottom Dock (Floating Overlays + Playback Bar)
                // Lays out SyncToLyricPill, LyricsSyncAdjusterBar, and KaraokeVocalSlider
                // directly above the actual height of LyricsPlaybackBar on every device & text scale.
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.only(
                          left: 16 + MediaQuery.paddingOf(context).left,
                          right: 14 + MediaQuery.paddingOf(context).right,
                          bottom: 10,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SyncToLyricPill(
                                    visible: _isLrc && _isUserScrolling,
                                    onTap: _syncToCurrentLyric,
                                  ),
                                  if (_showSyncAdjuster && _isLrc) ...[
                                    const SizedBox(height: 10),
                                    LyricsSyncAdjusterBar(
                                      onClose: () => setState(() => _showSyncAdjuster = false),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            ValueListenableBuilder<bool>(
                              valueListenable: audioHandler.isKaraokeModeNotifier,
                              builder: (context, isKaraoke, _) {
                                if (!isKaraoke) return const SizedBox.shrink();
                                return const Padding(
                                  padding: EdgeInsets.only(left: 10),
                                  child: KaraokeVocalSlider(),
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                      if (!_isFullscreen)
                        LyricsPlaybackBar(song: currentSong)
                      else
                        SizedBox(height: MediaQuery.paddingOf(context).bottom + 12),
                    ],
                  ),
                ),

                // 6. Floating Exit-Fullscreen Button
                if (_isFullscreen)
                  Positioned(
                    top: MediaQuery.of(context).padding.top + 10,
                    right: 16,
                    child: SafeArea(
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => setState(() => _isFullscreen = false),
                          borderRadius: BorderRadius.circular(20),
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: const Color(0xFF161224).withValues(alpha: 0.7),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
                            ),
                            child: const Icon(
                              Icons.fullscreen_exit_rounded,
                              color: Colors.white,
                              size: 24,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildLyricsBody(Song? song) {
    final state = audioHandler.lyricsStateNotifier.value;
    final lyrics = audioHandler.currentLyricsNotifier.value;

    if (state.status == LyricsStatus.loading && (lyrics == null || lyrics.trim().isEmpty)) {
      return const LyricsLoadingView();
    }

    if (state.status == LyricsStatus.error && (lyrics == null || lyrics.trim().isEmpty)) {
      return LyricsErrorView(
        error: state.error,
        onRetry: () => audioHandler.reloadLyrics(),
        onSearch: () => WrongLyricsSheet.show(context, song),
      );
    }

    if (state.status == LyricsStatus.rejectedMismatch && (lyrics == null || lyrics.trim().isEmpty)) {
      return LyricsRejectedMismatchView(
        onSearch: () => WrongLyricsSheet.show(context, song),
      );
    }

    if (lyrics == null || lyrics.trim().isEmpty) {
      return LyricsNotFoundView(
        onSearch: () => WrongLyricsSheet.show(context, song),
      );
    }

    final mediaQuery = MediaQuery.of(context);
    final isCompactHeight = AppDimensions.isCompactHeight(context);

    if (!_isLrc) {
      // Plain text unsynced lyrics: clean, beautifully spaced typography across full screen
      return SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          28 + mediaQuery.padding.left,
          _isFullscreen
              ? (mediaQuery.padding.top + (isCompactHeight ? 24 : 40))
              : (mediaQuery.padding.top + (isCompactHeight ? 60 : 80)),
          28 + mediaQuery.padding.right,
          _isFullscreen
              ? (isCompactHeight ? 32 : 60)
              : (mediaQuery.size.height * (isCompactHeight ? 0.25 : 0.22)),
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Text(
              Song.sanitize(lyrics),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 20,
                height: 2.2,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.35,
              ),
            ),
          ),
        ),
      );
    }

    // Synced LRC View with Center-Scrolling at eye-level (0.45)
    final screenHeight = mediaQuery.size.height;

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollStartNotification && notification.dragDetails != null) {
          _onUserScrollStart();
        } else if (notification is UserScrollNotification && notification.direction != ScrollDirection.idle) {
          _onUserScrollStart();
        } else if (notification is ScrollUpdateNotification && notification.dragDetails != null) {
          _onUserScrollStart();
        }
        return false;
      },
      child: Listener(
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            _onUserScrollStart();
          }
        },
        child: ListView.builder(
        controller: _scrollController,
        padding: EdgeInsets.only(
          top: screenHeight * (isCompactHeight ? 0.24 : 0.38),
          bottom: screenHeight * (isCompactHeight ? 0.30 : 0.48),
          left: 28 + mediaQuery.padding.left,
          right: (audioHandler.isKaraokeModeNotifier.value ? 72 : 28) + mediaQuery.padding.right,
        ),
        itemCount: _lines.length,
        itemBuilder: (context, idx) {
          final line = _lines[idx];

          return ValueListenableBuilder<int>(
            valueListenable: _activeIndexNotifier,
            builder: (context, activeIdx, _) {
              final isActive = idx == activeIdx;
              final int distance = (idx - activeIdx).abs();

              // Apple Music high-contrast typography & optical depth falloff
              final double opacity = isActive
                  ? 1.0
                  : (activeIdx == -1
                      ? 0.50
                      : (distance == 1
                          ? 0.38
                          : (distance == 2
                              ? 0.25
                              : 0.16)));

              final double fontSize = isActive ? 28.0 : 21.0;
              final FontWeight fontWeight = isActive ? FontWeight.w800 : FontWeight.w700;

              return Align(
                key: isActive ? _activeLineKey : null,
                alignment: Alignment.centerLeft,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _seekToLine(line, idx),
                  child: AnimatedOpacity(
                    opacity: opacity,
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOut,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: isActive ? 20.0 : 13.0,
                      ),
                      child: line.isBgm
                          ? BgmPulseIndicator(isActive: isActive)
                          : ValueListenableBuilder<bool>(
                              valueListenable: audioHandler.isKaraokeModeNotifier,
                              builder: (context, isKaraoke, _) {
                                return ValueListenableBuilder<LyricsLanguage>(
                                  valueListenable: audioHandler.lyricsLanguageNotifier,
                                  builder: (context, lang, _) {
                                    if (isActive) {
                                      return ValueListenableBuilder<Duration>(
                                        valueListenable: _activePositionNotifier,
                                        builder: (context, pos, _) {
                                          return KaraokeLineText(
                                            line: line,
                                            position: pos,
                                            isActive: true,
                                            isPlaying: _isPlaying,
                                            isKaraokeMode: isKaraoke,
                                            language: lang,
                                            fontSize: fontSize,
                                            fontWeight: fontWeight,
                                            baseColor: Colors.white,
                                            activeColor: Colors.white,
                                          );
                                        },
                                      );
                                    }

                                    return KaraokeLineText(
                                      line: line,
                                      position: _currentAudioPosition,
                                      isActive: false,
                                      isKaraokeMode: isKaraoke,
                                      language: lang,
                                      fontSize: fontSize,
                                      fontWeight: fontWeight,
                                      baseColor: Colors.white,
                                      activeColor: Colors.white,
                                    );
                                  },
                                );
                              },
                            ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
      ),
    );
  }
}
