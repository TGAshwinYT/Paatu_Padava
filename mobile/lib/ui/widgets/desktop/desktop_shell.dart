import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../services/audio/player_handler.dart';
import '../../screens/home_screen.dart';
import '../../screens/library/library_screen.dart';
import '../../screens/library/liked_songs_screen.dart';
import '../../screens/library/offline_screen.dart';
import '../../screens/search_screen.dart';
import '../../theme/app_theme.dart';
import 'desktop_lyrics_panel.dart';
import 'desktop_nav_controller.dart';
import 'desktop_player_bar.dart';
import 'desktop_queue_panel.dart';
import 'desktop_shell_scope.dart';
import 'desktop_sidebar.dart';

/// Adaptive Spotify-grade desktop shell with DPI-aware 4-tier layout,
/// nested `Navigator`, persistent left sidebar, resizable Queue/Lyrics panel,
/// global keyboard shortcuts, and 84px bottom `DesktopPlayerBar`.
class DesktopShell extends StatefulWidget {
  final DesktopLayoutTier tier;
  final DesktopNavController navController;
  final Widget? offlineBanner;

  const DesktopShell({
    super.key,
    required this.tier,
    required this.navController,
    this.offlineBanner,
  });

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  final TextEditingController _topSearchController = TextEditingController();
  final FocusNode _topSearchFocus = FocusNode();
  String? _activeRightPanel;
  double _rightPanelWidth = 320.0;

  @override
  void initState() {
    super.initState();
    _activeRightPanel = widget.tier == DesktopLayoutTier.wideDesktop ? 'queue' : null;
    HardwareKeyboard.instance.addHandler(_handleGlobalKey);
  }

  @override
  void didUpdateWidget(DesktopShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tier != widget.tier &&
        widget.tier == DesktopLayoutTier.wideDesktop &&
        _activeRightPanel == null) {
      _activeRightPanel = 'queue';
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalKey);
    _topSearchController.dispose();
    _topSearchFocus.dispose();
    super.dispose();
  }

  bool _isEditingText() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    if (focusContext.widget is EditableText) return true;
    return focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _handleGlobalKey(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final key = event.logicalKey;
    final isCtrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

    if (event is KeyDownEvent &&
        ((isCtrl && key == LogicalKeyboardKey.keyK) ||
            (!_isEditingText() && key == LogicalKeyboardKey.slash))) {
      _topSearchFocus.requestFocus();
      return true;
    }

    if (_isEditingText()) return false;

    if (event is KeyDownEvent && key == LogicalKeyboardKey.keyM) {
      widget.navController.toggleMute();
      return true;
    }

    if (event is KeyDownEvent && key == LogicalKeyboardKey.space) {
      final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
      if (focusWidget is InkWell || focusWidget is ElevatedButton || focusWidget is TextButton) {
        return false;
      }
      if (isAudioHandlerInitialized) {
        if (audioHandler.player.playing) {
          audioHandler.pause();
        } else {
          audioHandler.play();
        }
        return true;
      }
      return false;
    }

    if (key == LogicalKeyboardKey.arrowUp) {
      widget.navController.adjustVolume(0.05);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      widget.navController.adjustVolume(-0.05);
      return true;
    }

    if (!isAudioHandlerInitialized) return false;

    if (isCtrl && event is KeyDownEvent && key == LogicalKeyboardKey.arrowLeft) {
      audioHandler.skipToPrevious();
      return true;
    }
    if (isCtrl && event is KeyDownEvent && key == LogicalKeyboardKey.arrowRight) {
      audioHandler.skipToNext();
      return true;
    }
    if (!isCtrl && key == LogicalKeyboardKey.arrowLeft) {
      final target = audioHandler.player.position - const Duration(seconds: 5);
      audioHandler.seek(target < Duration.zero ? Duration.zero : target);
      return true;
    }
    if (!isCtrl && key == LogicalKeyboardKey.arrowRight) {
      final dur = audioHandler.player.duration ?? Duration.zero;
      final target = audioHandler.player.position + const Duration(seconds: 5);
      audioHandler.seek(dur > Duration.zero && target > dur ? dur : target);
      return true;
    }

    return false;
  }

  void _toggleRightPanel(String panel) {
    setState(() {
      _activeRightPanel = _activeRightPanel == panel ? null : panel;
    });
  }

  Widget _buildTabRoot(String tabId) {
    switch (tabId) {
      case 'search':
        return SearchScreen(externalQueryNotifier: widget.navController.searchQueryNotifier);
      case 'library':
        return const LibraryScreen();
      case 'liked':
        return const LikedSongsScreen();
      case 'downloads':
        return const OfflineScreen();
      case 'home':
      default:
        return const HomeScreen();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCompactRail = widget.tier == DesktopLayoutTier.compactRail;
    final showRightPanel = _activeRightPanel != null;

    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: DesktopShellScope(
        tier: widget.tier,
        navController: widget.navController,
        child: Column(
          children: [
            if (widget.offlineBanner != null) widget.offlineBanner!,
            Expanded(
              child: Row(
                children: [
                  DesktopSidebar(
                    navController: widget.navController,
                    isCompact: isCompactRail,
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        _buildTopBar(),
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final parentMq = MediaQuery.of(context);
                              return MediaQuery(
                                data: parentMq.copyWith(
                                  size: Size(constraints.maxWidth, constraints.maxHeight),
                                  padding: parentMq.padding.copyWith(bottom: 0),
                                ),
                                child: Navigator(
                                  key: widget.navController.navigatorKey,
                                  onGenerateRoute: (_) => MaterialPageRoute(
                                    builder: (_) => ValueListenableBuilder<String>(
                                      valueListenable: widget.navController.activeTabNotifier,
                                      builder: (context, tabId, _) => _buildTabRoot(tabId),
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
                  if (showRightPanel) _buildResizableRightPanel(_activeRightPanel!),
                ],
              ),
            ),
            DesktopPlayerBar(
              navController: widget.navController,
              activeRightPanel: _activeRightPanel,
              onToggleRightPanel: _toggleRightPanel,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: AppColors.bgDark,
        border: Border(
          bottom: BorderSide(color: Colors.white.withValues(alpha: 0.05)),
        ),
      ),
      child: Row(
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: widget.navController.canGoBack,
            builder: (_, canBack, __) => IconButton(
              tooltip: 'Back',
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                size: 17,
                color: canBack ? AppColors.textWhite : AppColors.textMuted,
              ),
              onPressed: canBack ? widget.navController.goBack : null,
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: widget.navController.canGoForward,
            builder: (_, canFwd, __) => IconButton(
              tooltip: 'Forward',
              icon: Icon(
                Icons.arrow_forward_ios_rounded,
                size: 17,
                color: canFwd ? AppColors.textWhite : AppColors.textMuted,
              ),
              onPressed: canFwd ? widget.navController.goForward : null,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: SizedBox(
                height: 36,
                child: TextField(
                  controller: _topSearchController,
                  focusNode: _topSearchFocus,
                  style: const TextStyle(color: AppColors.textWhite, fontSize: 13),
                  textInputAction: TextInputAction.search,
                  onSubmitted: widget.navController.submitSearch,
                  decoration: InputDecoration(
                    hintText: 'Search songs, artists, albums (Ctrl+K)',
                    hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 12.5),
                    prefixIcon: const Icon(Icons.search_rounded, size: 18, color: AppColors.textMuted),
                    filled: true,
                    fillColor: AppColors.surfaceElevated,
                    contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(18),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const Spacer(),
        ],
      ),
    );
  }

  Widget _buildResizableRightPanel(String panel) {
    return RepaintBoundary(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.resizeColumn,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: (details) {
                setState(() {
                  _rightPanelWidth = (_rightPanelWidth - details.delta.dx).clamp(260.0, 420.0);
                });
              },
              child: Container(
                width: 5,
                color: Colors.transparent,
              ),
            ),
          ),
          Container(
            width: _rightPanelWidth,
            decoration: BoxDecoration(
              color: AppColors.surfaceDark,
              border: Border(
                left: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
              ),
            ),
            child: Column(
              children: [
                Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
                    ),
                  ),
                  child: Row(
                    children: [
                      Text(
                        panel == 'lyrics' ? 'Synced Lyrics' : 'Queue',
                        style: const TextStyle(
                          color: AppColors.textWhite,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18, color: AppColors.textSecondary),
                        onPressed: () => setState(() => _activeRightPanel = null),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: panel == 'lyrics'
                      ? const DesktopLyricsPanel()
                      : const DesktopQueuePanel(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
