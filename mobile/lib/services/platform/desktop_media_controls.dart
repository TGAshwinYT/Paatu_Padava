import 'dart:async';
import 'dart:io';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:smtc_windows/smtc_windows.dart';
import 'app_logger.dart';
import '../audio/player_handler.dart';

/// Bridges Windows System Media Transport Controls (SMTC) hardware media keys
/// and lock-screen/flyout metadata with [PaatuAudioHandler].
class DesktopMediaControls {
  DesktopMediaControls._();

  static SMTCWindows? _smtc;
  static StreamSubscription<MediaItem?>? _mediaSub;
  static StreamSubscription<PlaybackState>? _stateSub;
  static StreamSubscription<PressedButton>? _buttonSub;
  static bool _initialized = false;

  static Future<void> init(PaatuAudioHandler handler) async {
    if (_initialized || kIsWeb || !Platform.isWindows) return;
    try {
      await SMTCWindows.initialize();
      final smtc = SMTCWindows(
        config: const SMTCConfig(
          playEnabled: true,
          pauseEnabled: true,
          nextEnabled: true,
          prevEnabled: true,
          stopEnabled: true,
          fastForwardEnabled: false,
          rewindEnabled: false,
        ),
      );
      _smtc = smtc;
      _initialized = true;

      _mediaSub = handler.mediaItem.listen((item) {
        if (item == null) {
          _smtc?.clearMetadata();
          return;
        }
        _smtc?.updateMetadata(
          MusicMetadata(
            title: item.title,
            artist: item.artist ?? 'Paatu Padava',
            album: item.album ?? '',
            thumbnail: item.artUri?.toString(),
          ),
        );
      });

      _stateSub = handler.playbackState.listen((state) {
        _smtc?.setPlaybackStatus(
          state.playing ? PlaybackStatus.playing : PlaybackStatus.paused,
        );
      });

      _buttonSub = smtc.buttonPressStream.listen((button) {
        switch (button) {
          case PressedButton.play:
            handler.play();
            break;
          case PressedButton.pause:
            handler.pause();
            break;
          case PressedButton.next:
            handler.skipToNext();
            break;
          case PressedButton.previous:
            handler.skipToPrevious();
            break;
          case PressedButton.stop:
            handler.stop();
            break;
          default:
            break;
        }
      });

      AppLogger.log('DesktopMediaControls', 'SMTC Windows media controls active.');
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'DesktopMediaControls.init');
    }
  }

  static Future<void> dispose() async {
    await _mediaSub?.cancel();
    await _stateSub?.cancel();
    await _buttonSub?.cancel();
    _mediaSub = null;
    _stateSub = null;
    _buttonSub = null;
    try {
      await _smtc?.disableSmtc();
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'DesktopMediaControls.disableSmtc');
    }
    try {
      await _smtc?.dispose();
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'DesktopMediaControls.dispose');
    }
    _smtc = null;
    _initialized = false;
  }
}
