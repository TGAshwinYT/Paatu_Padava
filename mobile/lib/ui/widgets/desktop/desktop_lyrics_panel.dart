import 'dart:async';
import 'package:flutter/material.dart';
import '../../../domain/models/lyrics_state.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/network/lyrics_client.dart';
import '../../screens/player/lyrics_screen.dart';
import '../../theme/app_theme.dart';

/// Real-time moving & auto-scrolling synced lyrics panel for `DesktopShell`.
class DesktopLyricsPanel extends StatefulWidget {
  const DesktopLyricsPanel({super.key});

  @override
  State<DesktopLyricsPanel> createState() => _DesktopLyricsPanelState();
}

class _DesktopLyricsPanelState extends State<DesktopLyricsPanel> {
  final ScrollController _scrollController = ScrollController();
  List<LyricLine> _lines = const [];
  int _activeIndex = -1;
  bool _userScrolling = false;
  Timer? _resumeScrollTimer;
  StreamSubscription<Duration>? _posSub;

  @override
  void initState() {
    super.initState();
    if (isAudioHandlerInitialized) {
      _parseLyrics(audioHandler.currentLyricsNotifier.value);
      audioHandler.currentLyricsNotifier.addListener(_onLyricsChanged);
      audioHandler.lyricsStateNotifier.addListener(_onLyricsChanged);
      _posSub = audioHandler.lyricsPositionStream.listen(_onPosition);
    }
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _resumeScrollTimer?.cancel();
    if (isAudioHandlerInitialized) {
      audioHandler.currentLyricsNotifier.removeListener(_onLyricsChanged);
      audioHandler.lyricsStateNotifier.removeListener(_onLyricsChanged);
    }
    _scrollController.dispose();
    super.dispose();
  }

  void _onLyricsChanged() {
    if (!mounted) return;
    _parseLyrics(audioHandler.currentLyricsNotifier.value ??
        audioHandler.lyricsStateNotifier.value.lyrics);
  }

  void _parseLyrics(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      setState(() {
        _lines = const [];
        _activeIndex = -1;
      });
      return;
    }
    final parsed = LyricsClient.parseLrc(raw);
    setState(() {
      _lines = parsed;
      _activeIndex = -1;
    });
  }

  void _onPosition(Duration pos) {
    if (!mounted || _lines.isEmpty) return;
    final offsetMs = audioHandler.lyricsOffsetMsNotifier.value;
    final effective = pos + Duration(milliseconds: offsetMs);
    int idx = -1;
    for (int i = 0; i < _lines.length; i++) {
      if (_lines[i].timestamp <= effective) {
        idx = i;
      } else {
        break;
      }
    }
    if (idx != _activeIndex) {
      setState(() => _activeIndex = idx);
      if (idx >= 0 && !_userScrolling && _scrollController.hasClients) {
        const itemExtent = 46.0;
        final viewport = _scrollController.position.viewportDimension;
        final target = ((idx * itemExtent) - (viewport * 0.38))
            .clamp(0.0, _scrollController.position.maxScrollExtent);
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isAudioHandlerInitialized) {
      return const Center(
        child: Text('Lyrics unavailable', style: TextStyle(color: AppColors.textMuted)),
      );
    }

    return RepaintBoundary(
      child: ValueListenableBuilder<LyricsState>(
        valueListenable: audioHandler.lyricsStateNotifier,
        builder: (context, state, _) {
          if (state.status == LyricsStatus.loading) {
            return const Center(
              child: CircularProgressIndicator(color: AppColors.neonViolet, strokeWidth: 2.5),
            );
          }

          if (_lines.isNotEmpty) {
            return Column(
              children: [
                Expanded(
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (n is ScrollStartNotification && n.dragDetails != null) {
                        _userScrolling = true;
                        _resumeScrollTimer?.cancel();
                        _resumeScrollTimer = Timer(const Duration(seconds: 4), () {
                          if (mounted) _userScrolling = false;
                        });
                      }
                      return false;
                    },
                    child: ListView.builder(
                      controller: _scrollController,
                      itemExtent: 46.0,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                      itemCount: _lines.length,
                      itemBuilder: (context, i) {
                        final active = i == _activeIndex;
                        return InkWell(
                          mouseCursor: SystemMouseCursors.click,
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => audioHandler.seek(_lines[i].timestamp),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: AnimatedDefaultTextStyle(
                              duration: const Duration(milliseconds: 160),
                              style: TextStyle(
                                color: active ? AppColors.textWhite : AppColors.textMuted,
                                fontSize: active ? 15.0 : 13.0,
                                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                              ),
                              child: Text(
                                _lines[i].text,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                  child: OutlinedButton.icon(
                    onPressed: () => LyricsScreen.open(context),
                    icon: const Icon(Icons.open_in_full_rounded, size: 15),
                    label: const Text('Full Lyrics View', style: TextStyle(fontSize: 12)),
                  ),
                ),
              ],
            );
          }

          final raw = state.lyrics;
          if (raw != null && raw.trim().isNotEmpty) {
            return SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Text(
                raw,
                style: const TextStyle(color: AppColors.textWhite, fontSize: 14, height: 1.65),
              ),
            );
          }

          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'No lyrics found for this track.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textMuted, fontSize: 13),
              ),
            ),
          );
        },
      ),
    );
  }
}
