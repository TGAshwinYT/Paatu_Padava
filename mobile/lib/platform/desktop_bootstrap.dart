import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import 'package:windows_single_instance/windows_single_instance.dart';
import '../services/platform/app_logger.dart';
import '../services/player/desktop_audio_adapter.dart';

/// Desktop-only bootstrapper for Windows/Linux/macOS lifecycle, storage paths,
/// audio backend initialization, single-instance guard, and system tray.
class DesktopBootstrap with WindowListener, TrayListener {
  DesktopBootstrap._();

  static final DesktopBootstrap _instance = DesktopBootstrap._();
  static Future<void> Function()? _onQuitCallback;
  static Timer? _saveBoundsTimer;
  static const _kWinW = 'desktop_win_w';
  static const _kWinH = 'desktop_win_h';
  static const _kWinX = 'desktop_win_x';
  static const _kWinY = 'desktop_win_y';
  static const _kWinMax = 'desktop_win_max';
  static bool _hiveInitialized = false;
  static bool _windowInitialized = false;
  static bool _trayReady = false;

  static bool get isTrayReady => _trayReady;

  static bool get isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  /// Initializes single-instance guard, OneDrive-safe storage paths (`%APPDATA%`),
  /// SQLite FFI, Hive, and `JustAudioMediaKit` BEFORE `PaatuAudioHandler` is created.
  static Future<void> initBeforeAudio({
    bool isTest = false,
    List<String> args = const [],
  }) async {
    if (!isDesktop || isTest) return;

    final supportDir = await getApplicationSupportDirectory();
    await AppLogger.init(baseDir: supportDir);

    if (Platform.isWindows) {
      try {
        await WindowsSingleInstance.ensureSingleInstance(
          args,
          'paatu_padava_desktop_instance',
          onSecondWindow: (_) async {
            await showWindow();
          },
        );
      } catch (e, stack) {
        AppLogger.recordError(e, stack, context: 'WindowsSingleInstance');
      }
    }

    if (!_hiveInitialized) {
      final hiveDir = Directory('${supportDir.path}/hive');
      if (!await hiveDir.exists()) {
        await hiveDir.create(recursive: true);
      }
      Hive.init(hiveDir.path);
      _hiveInitialized = true;
    }

    try {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final dbDir = Directory('${supportDir.path}/databases');
      if (!await dbDir.exists()) {
        await dbDir.create(recursive: true);
      }
      await databaseFactoryFfi.setDatabasesPath(dbDir.path);
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'DesktopBootstrap.sqfliteFfi');
    }

    try {
      JustAudioMediaKit.ensureInitialized(
        windows: Platform.isWindows,
        linux: Platform.isLinux,
        macOS: Platform.isMacOS,
      );
      DesktopAudioAdapter.isMediaKitActive = true;
      AppLogger.log('DesktopBootstrap', 'JustAudioMediaKit initialized.');
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'JustAudioMediaKit.ensureInitialized');
    }
  }

  /// Configures desktop window bounds, close-to-tray behavior, and system tray menu.
  static Future<void> initWindowAndTray({
    Future<void> Function()? onQuit,
    bool isTest = false,
  }) async {
    if (!isDesktop || isTest || _windowInitialized) return;
    _onQuitCallback = onQuit;
    _windowInitialized = true;

    try {
      await windowManager.ensureInitialized();
      Size initialSize = const Size(1280, 780);
      Offset? initialPos;
      bool startMaximized = false;
      try {
        final prefs = await SharedPreferences.getInstance();
        final w = prefs.getDouble(_kWinW);
        final h = prefs.getDouble(_kWinH);
        if (w != null && h != null && w >= 680 && h >= 540 && w <= 7680 && h <= 4320) {
          initialSize = Size(w, h);
        }
        final x = prefs.getDouble(_kWinX);
        final y = prefs.getDouble(_kWinY);
        if (x != null && y != null && x >= -100 && y >= -100 && x <= 7000 && y <= 4000) {
          initialPos = Offset(x, y);
        }
        startMaximized = prefs.getBool(_kWinMax) ?? false;
      } catch (_) {}

      final windowOptions = WindowOptions(
        size: initialSize,
        minimumSize: const Size(680, 540),
        center: initialPos == null,
        title: 'Paatu Padava',
        titleBarStyle: TitleBarStyle.hidden,
        backgroundColor: const Color(0xFF0A0812),
      );
      await windowManager.waitUntilReadyToShow(windowOptions, () async {
        await windowManager.setPreventClose(true);
        if (initialPos != null) {
          await windowManager.setPosition(initialPos);
        }
        if (startMaximized) {
          await windowManager.maximize();
        }
        await windowManager.show();
        await windowManager.focus();
      });
      windowManager.addListener(_instance);
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'DesktopBootstrap.windowManager');
    }

    try {
      trayManager.addListener(_instance);
      await trayManager.setIcon(
        Platform.isWindows ? 'assets/app_icon.ico' : 'assets/logo.png',
      );
      await trayManager.setToolTip('Paatu Padava');
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(key: 'show', label: 'Show Paatu Padava'),
            MenuItem.separator(),
            MenuItem(key: 'quit', label: 'Quit'),
          ],
        ),
      );
      _trayReady = true;
    } catch (e, stack) {
      _trayReady = false;
      AppLogger.recordError(e, stack, context: 'DesktopBootstrap.trayManager');
    }
  }

  static Future<void> showWindow() async {
    try {
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      await windowManager.show();
      await windowManager.focus();
    } catch (e) {
      AppLogger.debug('DesktopBootstrap', 'showWindow error: $e');
    }
  }

  static void _scheduleSaveWindowState() {
    _saveBoundsTimer?.cancel();
    _saveBoundsTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_saveWindowStateNow());
    });
  }

  static Future<void> _saveWindowStateNow() async {
    try {
      final isMin = await windowManager.isMinimized();
      if (isMin) return;
      final isMax = await windowManager.isMaximized();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kWinMax, isMax);
      if (!isMax) {
        final bounds = await windowManager.getBounds();
        if (bounds.width >= 680 &&
            bounds.height >= 540 &&
            bounds.left >= -100 &&
            bounds.top >= -100 &&
            bounds.left <= 7000 &&
            bounds.top <= 4000) {
          await prefs.setDouble(_kWinW, bounds.width);
          await prefs.setDouble(_kWinH, bounds.height);
          await prefs.setDouble(_kWinX, bounds.left);
          await prefs.setDouble(_kWinY, bounds.top);
        }
      }
    } catch (e) {
      AppLogger.debug('DesktopBootstrap', 'saveWindowState error: $e');
    }
  }

  static Future<void> quitApp() async {
    _saveBoundsTimer?.cancel();
    await _saveWindowStateNow();
    try {
      await _onQuitCallback?.call();
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'DesktopBootstrap.quitApp');
    } finally {
      try {
        await trayManager.destroy();
      } catch (e, stack) {
        AppLogger.recordError(e, stack, context: 'DesktopBootstrap.trayDestroy');
      }
      try {
        await windowManager.setPreventClose(false);
        await windowManager.destroy();
      } catch (e, stack) {
        AppLogger.recordError(e, stack, context: 'DesktopBootstrap.windowDestroy');
        exit(0);
      }
    }
  }

  /// Hides to system tray when the tray icon is active; otherwise quits cleanly
  /// so closing the window never leaves the app unreachable.
  static Future<void> handleCloseRequest() async {
    if (_trayReady) {
      await windowManager.hide();
    } else {
      await quitApp();
    }
  }

  @override
  void onWindowClose() {
    _saveBoundsTimer?.cancel();
    unawaited(_saveWindowStateNow());
    handleCloseRequest();
  }

  @override
  void onWindowResized() => _scheduleSaveWindowState();

  @override
  void onWindowMoved() => _scheduleSaveWindowState();

  @override
  void onWindowMaximize() => _scheduleSaveWindowState();

  @override
  void onWindowUnmaximize() => _scheduleSaveWindowState();

  @override
  void onTrayIconMouseDown() {
    showWindow();
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    if (menuItem.key == 'show') {
      showWindow();
    } else if (menuItem.key == 'quit') {
      quitApp();
    }
  }
}
