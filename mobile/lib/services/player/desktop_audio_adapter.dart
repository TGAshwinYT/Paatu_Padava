import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import '../platform/app_logger.dart';
import '../audio/equalizer_service.dart';
import '../audio/active_player_facade.dart';

/// Platform adapter isolating desktop (`just_audio_media_kit`) player setup
/// and Android-only `AudioSession` / `EqualizerService` boundaries so
/// `player_handler.dart` remains modular and desktop-safe.
class DesktopAudioAdapter {
  DesktopAudioAdapter._();

  static bool get isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  /// `audio_session` is only implemented on Android, iOS, and macOS.
  static bool get supportsAudioSession =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

  /// Constructs an [AudioPlayer] with Android load-control tuning on mobile
  /// and clean `media_kit` defaults on desktop.
  static AudioPlayer createPlayer({
    bool handleInterruptions = true,
    bool androidApplyAudioAttributes = true,
    bool isStandby = false,
  }) {
    if (isDesktop) {
      return AudioPlayer(handleInterruptions: handleInterruptions);
    }
    return AudioPlayer(
      handleInterruptions: handleInterruptions,
      audioLoadConfiguration: AudioLoadConfiguration(
        androidLoadControl: isStandby
            ? const AndroidLoadControl(
                minBufferDuration: Duration(seconds: 4),
                maxBufferDuration: Duration(seconds: 10),
                bufferForPlaybackDuration: Duration(milliseconds: 500),
                bufferForPlaybackAfterRebufferDuration: Duration(seconds: 2),
                backBufferDuration: Duration.zero,
              )
            : const AndroidLoadControl(
                minBufferDuration: Duration(seconds: 20),
                maxBufferDuration: Duration(seconds: 50),
                bufferForPlaybackDuration: Duration(milliseconds: 1000),
                bufferForPlaybackAfterRebufferDuration: Duration(seconds: 3),
                backBufferDuration: Duration(seconds: 10),
              ),
      ),
      androidApplyAudioAttributes: androidApplyAudioAttributes,
    );
  }

  /// Binds Android's hardware 5-band equalizer to [ActivePlayerFacade] so it
  /// reattaches automatically when active/standby players swap roles.
  static void bindEqualizerFacade(ActivePlayerFacade facade) {
    if (isDesktop) return;
    int? initialSessionId;
    try {
      initialSessionId = facade.activePlayer.androidAudioSessionId;
    } catch (e) {
      AppLogger.debug(
        'PaatuAudioHandler',
        'Android audio session ID not available: $e',
      );
    }
    EqualizerService.bindToPlayerSession(
      facade.androidAudioSessionIdStream,
      initialSessionId: initialSessionId,
    );
  }

  /// Binds Android's hardware 5-band equalizer only on mobile platforms.
  static void bindEqualizer(AudioPlayer player) {
    if (isDesktop) return;
    int? initialSessionId;
    try {
      initialSessionId = player.androidAudioSessionId;
    } catch (e) {
      AppLogger.debug(
        'PaatuAudioHandler',
        'Android audio session ID not available: $e',
      );
    }
    EqualizerService.bindToPlayerSession(
      player.androidAudioSessionIdStream,
      initialSessionId: initialSessionId,
    );
  }

  /// Direct-URI fallback source when stream-byte sources are unsupported.
  static AudioSource buildFallbackUriSource(
    String streamUrl, {
    Map<String, String>? headers,
    Object? tag,
  }) {
    return AudioSource.uri(
      Uri.parse(streamUrl),
      headers: headers,
      tag: tag,
    );
  }
}
