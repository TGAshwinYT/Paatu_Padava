import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'home_screen.dart';
import 'search_screen.dart';
import 'library/library_screen.dart';
import '../theme/app_dimensions.dart';
import '../widgets/desktop/desktop_nav_controller.dart';
import '../widgets/desktop/desktop_shell.dart';
import '../widgets/mini_player.dart';
import '../widgets/navigation/mobile_landscape_shell.dart';
import '../../services/audio/player_handler.dart';
import '../../services/network/api_client.dart';
import '../../services/network/connectivity_service.dart';
import '../../services/platform/app_update_service.dart';
import '../widgets/update_available_dialog.dart';
import '../../services/storage/settings_manager.dart';
import '../../services/storage/sync_manager.dart';
import '../../services/storage/playback_persistence_service.dart';
import '../../services/storage/cache_manager.dart';
import '../../domain/models/app_error.dart';

class MainNavigation extends StatefulWidget {
  const MainNavigation({Key? key}) : super(key: key);

  @override
  State<MainNavigation> createState() => _MainNavigationState();
}

class _MainNavigationState extends State<MainNavigation> with WidgetsBindingObserver {
  int _currentIndex = 0;
  Timer? _errorFadeTimer;
  Timer? _playbackSaveTimer;
  final DesktopNavController _desktopNavController = DesktopNavController();

  final List<Widget> _screens = const [
    HomeScreen(),
    SearchScreen(),
    LibraryScreen(),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ConnectivityService.init();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_checkForAppUpdate());
    });
    if (isAudioHandlerInitialized) {
      audioHandler.playbackErrorNotifier.addListener(_onPlaybackError);
    }
    ApiClient.rateLimitNotice.addListener(_onRateLimitNotice);
    _playbackSaveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (isAudioHandlerInitialized &&
          audioHandler.player.playing &&
          audioHandler.queueHandler.queue.isNotEmpty) {
        PlaybackPersistenceService.saveState(
          queue: audioHandler.queueHandler.queue,
          index: audioHandler.queueHandler.currentIndex,
          positionMs: audioHandler.player.position.inMilliseconds,
          shuffleEnabled: audioHandler.queueHandler.isShuffleEnabled,
        );
      }
    });
  }

  @override
  void dispose() {
    _errorFadeTimer?.cancel();
    _playbackSaveTimer?.cancel();
    _desktopNavController.dispose();
    if (isAudioHandlerInitialized) {
      audioHandler.playbackErrorNotifier.removeListener(_onPlaybackError);
    }
    ApiClient.rateLimitNotice.removeListener(_onRateLimitNotice);
    ConnectivityService.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _checkForAppUpdate() async {
    final info = await AppUpdateService.checkForUpdate(manual: false);
    if (!mounted || info == null) return;
    if (info.updateAvailable || info.forceUpdate) {
      await UpdateAvailableDialog.show(context, info);
    }
  }

  void _onRateLimitNotice() {
    final notice = ApiClient.rateLimitNotice.value;
    if (notice == null || !mounted) return;
    final isDesktop =
        AppDimensions.desktopTier(context) != DesktopLayoutTier.mobile;
    final hasActiveMiniPlayer = audioHandler.currentSong != null;

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          isDesktop ? 96 : (hasActiveMiniPlayer ? 88 : 16),
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        backgroundColor: const Color(0xFF92400E),
        duration: const Duration(seconds: 4),
        content: Text(
          notice.message,
          style: GoogleFonts.outfit(color: Colors.white, fontSize: 13),
        ),
      ),
    );
  }

  void _onPlaybackError() {
    final err = audioHandler.playbackErrorNotifier.value;
    if (err == null || !mounted) return;
    final isDesktop =
        AppDimensions.desktopTier(context) != DesktopLayoutTier.mobile;
    final hasActiveMiniPlayer = audioHandler.currentSong != null;

    _errorFadeTimer?.cancel();
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          isDesktop ? 96 : (hasActiveMiniPlayer ? 88 : 16),
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        content: Row(
          children: [
            const Icon(Icons.error_outline_rounded, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                err.userMessage,
                style: GoogleFonts.outfit(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500),
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFFEF4444),
        duration: const Duration(milliseconds: 2800),
        action: err.actionLabel != null
            ? SnackBarAction(
                label: err.actionLabel!,
                textColor: Colors.white,
                onPressed: () {
                  if (err.actionType == AppActionType.skipSong) {
                    audioHandler.skipToNext();
                  }
                },
              )
            : null,
      ),
    );

    // Auto-clear error state after banner fades out so it does not persist in memory
    _errorFadeTimer = Timer(const Duration(milliseconds: 3000), () {
      if (mounted && audioHandler.playbackErrorNotifier.value == err) {
        audioHandler.playbackErrorNotifier.value = null;
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      debugPrint('[MainNavigation] App resumed cleanly. Triggering connection check, sync, and cache audit...');
      ConnectivityService.resumePolling();
      ConnectivityService.checkConnection();
      SyncManager.syncAll();
      CacheManager.autoEvictOldCache();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      final keepPolling = isAudioHandlerInitialized &&
          (audioHandler.player.playing ||
              audioHandler.queueHandler.isRecovering ||
              audioHandler.queueHandler.isStalledByNetwork);
      if (!keepPolling) {
        ConnectivityService.pausePolling();
      }
      if (isAudioHandlerInitialized && audioHandler.queueHandler.queue.isNotEmpty) {
        audioHandler.queueHandler.persistCurrentSession();
      }
    }
  }

  Widget _buildOfflineBanner({bool isDesktop = false}) {
    return ValueListenableBuilder<bool>(
      valueListenable: ConnectivityService.isOnline,
      builder: (context, isOnline, _) {
        if (isOnline) return const SizedBox.shrink();
        return Material(
          color: const Color(0xFFDC2626),
          child: InkWell(
            onTap: () {
              if (isDesktop) {
                _desktopNavController.selectTab('downloads');
              } else {
                setState(() => _currentIndex = 2); // Switch to Library / Downloads tab
              }
            },
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: const [
                    Icon(Icons.wifi_off_rounded, color: Colors.white, size: 16),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        "You're offline. Tap to view your downloaded songs.",
                        style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                    Icon(Icons.arrow_forward_ios_rounded, color: Colors.white, size: 12),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<DesktopLayoutPreference>(
      valueListenable: SettingsManager.desktopLayoutPreferenceNotifier,
      builder: (context, pref, _) {
        final tier = AppDimensions.desktopTier(context, preference: pref);
        if (tier != DesktopLayoutTier.mobile) {
          return ValueListenableBuilder<bool>(
            valueListenable: _desktopNavController.canGoBack,
            builder: (context, canGoBack, _) {
              return PopScope(
                canPop: !canGoBack,
                onPopInvokedWithResult: (didPop, result) {
                  if (!didPop && canGoBack) _desktopNavController.goBack();
                },
                child: DesktopShell(
                  tier: tier,
                  navController: _desktopNavController,
                  offlineBanner: _buildOfflineBanner(isDesktop: true),
                ),
              );
            },
          );
        }

        return PopScope(
      canPop: _currentIndex == 0,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        // If not on Home tab, navigate back to Home instead of exiting app
        if (_currentIndex != 0) {
          setState(() => _currentIndex = 0);
        }
      },
      child: AppDimensions.isPhoneLandscape(context)
          ? MobileLandscapeShell(
              currentIndex: _currentIndex,
              onDestinationSelected: (index) =>
                  setState(() => _currentIndex = index),
              screens: _screens,
              offlineBanner: _buildOfflineBanner(),
            )
          : Scaffold(
        backgroundColor: const Color(0xFF0D0B14),
        body: Column(
          children: [
            _buildOfflineBanner(),
            Expanded(
              child: Stack(
                children: [
                  // IndexedStack maintains scroll & search state across tabs
                  IndexedStack(
                    index: _currentIndex,
                    children: _screens,
                  ),

                  // Docked / Floating Mini Player above Bottom Nav
                  const Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: MiniPlayer(),
                  ),
                ],
              ),
            ),
          ],
        ),
        bottomNavigationBar: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF161224),
            border: Border(
              top: BorderSide(
                color: Colors.white.withValues(alpha: 0.06),
                width: 1,
              ),
            ),
          ),
          child: BottomNavigationBar(
            currentIndex: _currentIndex,
            onTap: (index) => setState(() => _currentIndex = index),
            backgroundColor: Colors.transparent,
            elevation: 0,
            selectedItemColor: const Color(0xFFA855F7),
            unselectedItemColor: const Color(0xFF64748B),
            selectedLabelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
            unselectedLabelStyle: const TextStyle(fontSize: 12),
            type: BottomNavigationBarType.fixed,
            items: const [
              BottomNavigationBarItem(
                icon: Icon(Icons.home_rounded),
                label: 'Home',
              ),
              BottomNavigationBarItem(
                icon: Icon(Icons.search_rounded),
                label: 'Search',
              ),
              BottomNavigationBarItem(
                icon: Icon(Icons.library_music_rounded),
                label: 'Library',
              ),
            ],
          ),
        ),
      ),
        );
      },
    );
  }
}
