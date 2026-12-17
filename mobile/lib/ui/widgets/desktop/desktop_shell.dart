import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/player/desktop_audio_adapter.dart';
import '../../screens/home_screen.dart';
import '../../screens/library/library_screen.dart';
import '../../screens/library/liked_songs_screen.dart';
import '../../screens/library/offline_screen.dart';
import '../../screens/search_screen.dart';
import '../../screens/settings/settings_screen.dart';
import '../../theme/app_theme.dart';
import 'desktop_lyrics_panel.dart';
import 'desktop_nav_controller.dart';
import 'desktop_player_bar.dart';
import 'desktop_queue_panel.dart';
import 'desktop_shell_scope.dart';
import 'desktop_sidebar.dart';
import 'desktop_title_bar.dart';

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
  String? _activeRightPanel;
  double _rightPanelWidth = 320.0;
  bool? _sidebarCompactOverride;
  final Set<int> _visitedTabs = {0};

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
    super.dispose();
  }

  bool _isEditingText() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    if (focusContext.widget is EditableText) return true;
    return focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _isInteractiveControlFocused() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    final w = focusContext.widget;
    if (w is Slider ||
        w is Scrollable ||
        w is Switch ||
        w is Checkbox ||
        w is Radio ||
        w is DropdownButton ||
        w is PopupMenuItem ||
        w is MenuItemButton) {
      return true;
    }
    return focusContext.findAncestorWidgetOfExactType<Slider>() != null ||
        focusContext.findAncestorWidgetOfExactType<Scrollable>() != null ||
        focusContext.findAncestorWidgetOfExactType<PopupMenuItem>() != null ||
        focusContext.findAncestorWidgetOfExactType<MenuItemButton>() != null ||
        focusContext.findAncestorWidgetOfExactType<DropdownButton>() != null ||
        focusContext.findAncestorWidgetOfExactType<TabBar>() != null;
  }

  bool _isActivatableControlFocused() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    final w = focusContext.widget;
    return w is InkWell ||
        w is ElevatedButton ||
        w is TextButton ||
        w is IconButton ||
        w is FilledButton ||
        w is OutlinedButton ||
        w is Switch ||
        w is Checkbox ||
        w is Radio ||
        w is ListTile ||
        w is MenuItemButton ||
        focusContext.findAncestorWidgetOfExactType<PopupMenuItem>() != null ||
        focusContext.findAncestorWidgetOfExactType<MenuItemButton>() != null;
  }

  bool _handleGlobalKey(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final key = event.logicalKey;
    final isCtrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;
    final isShift = HardwareKeyboard.instance.isShiftPressed;

    if (event is KeyDownEvent &&
        ((isCtrl && !isAlt && key == LogicalKeyboardKey.keyK) ||
            (!isCtrl &&
                !isAlt &&
                !isShift &&
                !_isEditingText() &&
                !_isInteractiveControlFocused() &&
                key == LogicalKeyboardKey.slash))) {
      widget.navController.selectTab('search');
      return true;
    }

    if (_isEditingText()) return false;

    if (event is KeyDownEvent &&
        !isCtrl &&
        !isAlt &&
        !isShift &&
        !_isInteractiveControlFocused() &&
        key == LogicalKeyboardKey.keyM) {
      widget.navController.toggleMute();
      return true;
    }

    if (event is KeyDownEvent && !isCtrl && !isAlt && key == LogicalKeyboardKey.space) {
      if (_isActivatableControlFocused()) {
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

    if (!isCtrl && (isAlt || isShift || _isInteractiveControlFocused())) return false;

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

  static const List<String> _tabOrder = [
    'home',
    'search',
    'library',
    'liked',
    'downloads',
    'settings',
  ];

  static final List<Widget Function()> _tabBuilders = [
    () => const HomeScreen(),
    () => const SearchScreen(),
    () => const LibraryScreen(),
    () => const LikedSongsScreen(),
    () => const OfflineScreen(),
    () => const SettingsScreen(),
  ];

  Widget _buildTabRoot(String tabId) {
    final rawIdx = _tabOrder.indexOf(tabId);
    final idx = rawIdx >= 0 ? rawIdx : 0;
    _visitedTabs.add(idx);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1120),
        child: IndexedStack(
          index: idx,
          children: List<Widget>.generate(
            _tabBuilders.length,
            (i) => _visitedTabs.contains(i)
                ? _tabBuilders[i]()
                : const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isCompactRail =
        _sidebarCompactOverride ?? (widget.tier == DesktopLayoutTier.compactRail);
    final showRightPanel = _activeRightPanel != null;

    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: DesktopShellScope(
        tier: widget.tier,
        navController: widget.navController,
        child: SafeArea(
          top: !DesktopAudioAdapter.isDesktop,
          bottom: !DesktopAudioAdapter.isDesktop,
          left: !DesktopAudioAdapter.isDesktop,
          right: !DesktopAudioAdapter.isDesktop,
          child: Column(
          children: [
            if (widget.offlineBanner != null) widget.offlineBanner!,
            Expanded(
              child: Row(
                children: [
                  DesktopSidebar(
                    navController: widget.navController,
                    isCompact: isCompactRail,
                    onToggleCollapse: () => setState(() {
                      _sidebarCompactOverride = !isCompactRail;
                    }),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        DesktopTitleBar(
                          navController: widget.navController,
                        ),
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
      ),
    );
  }

  Widget _buildResizableRightPanel(String panel) {
    final isLyrics = panel == 'lyrics';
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
                        isLyrics ? 'Lyrics' : 'Queue',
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
                  child: isLyrics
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
