import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:audio_service/audio_service.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'services/platform/app_logger.dart';
import 'services/auth/auth_manager.dart';
import 'services/storage/download_manager.dart';
import 'services/storage/favorites_manager.dart';
import 'services/storage/search_history_manager.dart';
import 'services/search/search_service.dart';
import 'services/search/lyrics_search_service.dart';
import 'services/storage/settings_manager.dart';
import 'services/storage/playlist_manager.dart';
import 'services/storage/playback_persistence_service.dart';
import 'services/audio/player_handler.dart';
import 'services/storage/history_manager.dart';
import 'services/auth/supabase_service.dart';
import 'services/storage/cache_manager.dart';
import 'services/platform/desktop_media_controls.dart';
import 'services/platform/battery_optimization_service.dart';
import 'services/storage/blacklist_manager.dart';
import 'services/storage/catalog_database.dart';
import 'services/network/cover_art_resolver.dart';
import 'services/youtube/unplayable_track_store.dart';
import 'services/network/dynamic_scraper_config_service.dart';
import 'services/network/innertube_config_service.dart';
import 'services/storage/sync_manager.dart';
import 'services/party/party_sync_coordinator.dart';
import 'services/storage/recent_containers_manager.dart';
import 'logic/stream_resolver.dart';
import 'platform/desktop_bootstrap.dart';
import 'services/player/desktop_audio_adapter.dart';
import 'ui/theme/app_theme.dart';
import 'ui/screens/main_navigation.dart';

Future<void> _initSupabase() async {
  try {
    await SupabaseService.init().timeout(const Duration(seconds: 5));
  } catch (e, stack) {
    AppLogger.recordError(e, stack, context: 'SupabaseService.init');
  }
}

Future<void> main() async {
  runZonedGuarded(() async {
    await _bootstrapApp();
  }, (error, stack) {
    AppLogger.recordError(error, stack, context: 'runZonedGuarded');
  });
}

@visibleForTesting
Future<void> bootstrapAppForTest() => _bootstrapApp(isTest: true);

Future<void> _bootstrapApp({bool isTest = false}) async {
  WidgetsFlutterBinding.ensureInitialized();

  if (!isTest) {
    // 1. Catch framework-level errors (widget build, layout assertions)
    FlutterError.onError = (FlutterErrorDetails details) {
      FlutterError.presentError(details);
      AppLogger.recordError(details.exception, details.stack, context: 'FlutterError.onError');
    };

    // 2. Catch uncaught platform / isolate errors
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      AppLogger.recordError(error, stack, context: 'PlatformDispatcher.onError');
      return true; // Mark as handled to prevent abrupt native teardown where possible
    };
  }

    // Set system UI overlay style (dark status bar and harmonized navigation bar)
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Color(0xFF0D0B14),
        systemNavigationBarIconBrightness: Brightness.light,
      ),
    );

    // 3. Bound in-memory image cache to 64 MB (100 images) to eliminate OOMs during long catalog browsing
    CacheManager.configureMemoryLimits();


    // 4. Ultra-fast cold start: only await local Hive engine, user settings, and audio service
    if (DesktopBootstrap.isDesktop && !isTest) {
      try {
        await DesktopBootstrap.initBeforeAudio(isTest: isTest);
      } catch (e, stack) {
        AppLogger.recordError(e, stack, context: 'DesktopBootstrap.initBeforeAudio');
        await Hive.initFlutter();
      }
    } else {
      await Hive.initFlutter();
      if (!isTest) {
        DesktopAudioAdapter.ensureMediaKitAndroidInitialized();
      }
    }
    try {
      await SettingsManager.init();
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'SettingsManager.init');
    }

    // 5. Initialize background AudioService engine (or direct PaatuAudioHandler on desktop)
    Object? audioInitError;
    try {
      if (DesktopBootstrap.isDesktop) {
        audioHandler = PaatuAudioHandler();
        if (!isTest) unawaited(DesktopMediaControls.init(audioHandler));
        AppLogger.log('Main', 'PaatuAudioHandler initialized directly for desktop.');
      } else {
        audioHandler = await AudioService.init(
          builder: () => PaatuAudioHandler(),
          config: const AudioServiceConfig(
            androidNotificationChannelId: 'com.paatupaadava.music.channel.audio',
            androidNotificationChannelName: 'Paatu Padava Playback',
            androidNotificationOngoing: false,
            androidStopForegroundOnPause: false,
            androidNotificationIcon: 'drawable/ic_notification',
          ),
        );
        AppLogger.log('Main', 'AudioService initialized successfully.');
      }
      if (!isTest) {
        unawaited(() async {
          final saved = await PlaybackPersistenceService.loadState();
          if (saved != null && saved.queue.isNotEmpty && audioHandler.currentSong == null) {
            audioHandler.queueHandler.restorePausedSession(
              saved.queue,
              initialIndex: saved.index,
              initialPosition: saved.position,
              shuffleEnabled: saved.shuffleEnabled,
              repeatMode: saved.repeatMode,
            );
          }
        }());
      }
    } catch (e, stack) {
      audioInitError = e;
      AppLogger.recordError(e, stack, context: 'AudioService.init');
    }

    if (audioInitError != null) {
      runApp(AudioFatalErrorApp(error: audioInitError));
      return;
    }

    // 6. Mount and render application frame immediately (< 100ms cold start)
    runApp(const PaatuPadavaApp());

    // 7. Defer local databases, catalog indices, and cloud sync to post-first-frame
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (DesktopBootstrap.isDesktop && !isTest) {
        unawaited(
          DesktopBootstrap.initWindowAndTray(
            onQuit: () async {
              await DesktopMediaControls.dispose();
              await audioHandler.stop();
            },
            isTest: isTest,
          ),
        );
      }
      unawaited(_initDeferredServices());
    });
}

Future<void> _initDeferredServices() async {
  // Local storage boxes & catalog database deferred post-frame
  try {
    await Future.wait([
      FavoritesManager.init(),
      HistoryManager.init(),
      SearchHistoryManager.init(),
      DownloadManager.init(),
      PlaylistManager.init(),
      CoverArtResolver.init(),
      UnplayableTrackStore.init(),
      Hive.openBox('home_feed_cache'),
      AuthManager.initLocalCache(),
      BlacklistManager.init(),
      CatalogDatabase.init(),
      RecentContainersManager.init(),
      DynamicScraperConfigService.initLocal(),
      DefaultStreamResolver.init(),
      SearchClickFeedbackService.init(),
      LyricsSearchService.instance.init(),
    ]);
    final cachedUid = AuthManager.currentUser?.id;
    if (cachedUid != null && cachedUid.isNotEmpty && cachedUid != 'guest') {
      await PlaylistManager.onUserAuthenticated(cachedUid);
    }
    unawaited(CatalogVocabularyService.init());
  } catch (e, stack) {
    AppLogger.recordError(e, stack, context: 'Deferred Hive boxes init');
  }

  // File-based logging
  try {
    await AppLogger.init();
  } catch (e, stack) {
    AppLogger.recordError(e, stack, context: 'AppLogger.init');
  }

  // Supabase cloud backend and authentication session check
  try {
    await _initSupabase();
    await AuthManager.init();
    if (SupabaseService.currentUser != null) {
      unawaited(SyncManager.syncAll());
    }
  } catch (e, stack) {
    AppLogger.recordError(e, stack, context: 'Supabase/Auth init');
  }

  // Dynamic remote client configs
  try {
    await InnerTubeConfigService.initialize();
  } catch (e, stack) {
    AppLogger.recordError(e, stack, context: 'InnerTubeConfigService.initialize');
  }

  // Audio cache eviction in background (>400MB or >7 days old)
  CacheManager.autoEvictOldCache();

  // Android 13+ runtime notification permission request
  unawaited(BatteryOptimizationService.requestNotificationPermission());
  unawaited(DownloadManager.triggerSmartDownloads());
  FavoritesManager.favoritesNotifier.addListener(() {
    unawaited(DownloadManager.triggerSmartDownloads());
  });

  // Guard joiner speaker mode against conflicting manual song playback
  PartySyncCoordinator.onJoinerManualPlayAttempted = (targetSong) async {
    final navContext = PaatuPadavaApp.navigatorKey.currentContext;
    if (navContext == null) {
      await PartySyncCoordinator.leaveParty();
      await audioHandler.playSong(targetSong);
      return;
    }
    final shouldLeave = await showDialog<bool>(
      context: navContext,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Party Speaker Active', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
        content: Text(
          'Your phone is synced as a speaker in Party Mode (${PartySyncCoordinator.partyCode ?? ""}). Do you want to leave the party to play "${targetSong.title}"?',
          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Stay in Party', style: TextStyle(color: Color(0xFF94A3B8))),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF6366F1)),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Leave & Play', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (shouldLeave == true) {
      await PartySyncCoordinator.leaveParty();
      await audioHandler.playSong(targetSong);
    }
  };
}

class AudioFatalErrorApp extends StatelessWidget {
  final Object error;
  const AudioFatalErrorApp({Key? key, required this.error}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Paatu Padava',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
      ),
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.music_off_rounded,
                    size: 56,
                    color: Colors.redAccent,
                  ),
                ),
                const SizedBox(height: 24),
                const Text(
                  'Audio Engine Error',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Text(
                  'The background audio playback service failed to initialize:\n$error',
                  style: TextStyle(
                    fontSize: 14,
                    color: Colors.white.withValues(alpha: 0.7),
                    height: 1.4,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 32),
                ElevatedButton.icon(
                  onPressed: () => main(),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Restart App'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF6366F1),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PaatuPadavaApp extends StatelessWidget {
  const PaatuPadavaApp({Key? key}) : super(key: key);

  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: SettingsManager.themeModeNotifier,
      builder: (context, themeMode, _) {
        return MaterialApp(
          navigatorKey: navigatorKey,
          title: 'Paatu Padava',
          debugShowCheckedModeBanner: false,
          themeMode: ThemeMode.dark,
          darkTheme: AppTheme.getTheme(themeMode),
          builder: (context, child) {
            final mediaQuery = MediaQuery.of(context);
            final clampedScaler = mediaQuery.textScaler.clamp(
              minScaleFactor: 0.85,
              maxScaleFactor: 1.30,
            );
            return MediaQuery(
              data: mediaQuery.copyWith(textScaler: clampedScaler),
              child: child!,
            );
          },
          home: const MainNavigation(),
        );
      },
    );
  }
}
