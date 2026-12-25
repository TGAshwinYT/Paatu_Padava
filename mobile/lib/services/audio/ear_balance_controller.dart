import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import '../../platform/audio_platform.dart';
import '../platform/app_logger.dart';
import '../storage/settings_manager.dart';
import 'device_connect_coordinator.dart';
import 'ear_balance_route_resolver.dart';

/// Coordinates route-gated, per-device Ear Balance updates with a 450ms route-change debounce.
class EarBalanceController {
  EarBalanceController._();
  static final EarBalanceController instance = EarBalanceController._();

  static const double safeLimitDb = 12.0;
  static const double maxLimitDb = 24.0;

  final ValueNotifier<EarBalanceRouteInfo> activeRouteNotifier = ValueNotifier<EarBalanceRouteInfo>(
    const EarBalanceRouteInfo(
      category: RouteCategory.speaker,
      deviceKey: 'local:speaker',
      displayName: 'This Phone',
      isAutoRecognized: true,
    ),
  );

  final ValueNotifier<double> effectiveBalanceDbNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<double> effectiveMakeupDbNotifier = ValueNotifier<double>(0.0);

  Timer? _routeDebounce;
  bool _initialized = false;

  void init() {
    if (_initialized) return;
    _initialized = true;
    DeviceConnectCoordinator.instance.currentDeviceNotifier.addListener(_onRouteChanged);
    SettingsManager.headphoneOnlyBalanceNotifier.addListener(_recomputeAndApply);
    SettingsManager.headphoneBalanceDbByDeviceNotifier.addListener(_recomputeAndApply);
    SettingsManager.bluetoothHeadphoneChoicesNotifier.addListener(_onRouteChangedImmediate);
    SettingsManager.monoAudioEnabledNotifier.addListener(_recomputeAndApply);
    SettingsManager.makeupGainDbNotifier.addListener(_recomputeAndApply);
    SettingsManager.desktopTreatOutputAsHeadphonesNotifier.addListener(_onRouteChangedImmediate);
    _onRouteChangedImmediate();
  }

  void _onRouteChanged() {
    _routeDebounce?.cancel();
    _routeDebounce = Timer(const Duration(milliseconds: 450), _onRouteChangedImmediate);
  }

  void _onRouteChangedImmediate() {
    final device = DeviceConnectCoordinator.instance.currentDeviceNotifier.value;
    activeRouteNotifier.value = EarBalanceRouteResolver.resolve(
      device,
      bluetoothChoices: SettingsManager.bluetoothHeadphoneChoices,
      desktopTreatAsHeadphones: SettingsManager.desktopTreatOutputAsHeadphones,
    );
    _recomputeAndApply();
  }

  /// Evaluates current route & settings and pushes effective gains to native DSP.
  Future<void> _recomputeAndApply() async {
    final route = activeRouteNotifier.value;
    final headphoneOnly = SettingsManager.isHeadphoneOnlyBalanceEnabled;
    final canApplyBalance = !headphoneOnly || route.isHeadphones;

    final rawDb = SettingsManager.headphoneBalanceDbByDevice[route.deviceKey] ?? 0.0;
    final effectiveDb = canApplyBalance ? rawDb.clamp(-maxLimitDb, maxLimitDb) : 0.0;
    final effectiveMakeup = canApplyBalance ? SettingsManager.makeupGainDb.clamp(0.0, 3.0) : 0.0;

    effectiveBalanceDbNotifier.value = effectiveDb;
    effectiveMakeupDbNotifier.value = effectiveMakeup;

    await AudioPlatform.setEarBalance(
      balanceDb: effectiveDb,
      makeupDb: effectiveMakeup,
      mono: SettingsManager.isMonoAudioEnabled,
      routeType: route.isHeadphones ? 'headphones' : 'speaker',
    );
  }

  /// Re-evaluates immediately (useful in unit tests or after user confirms BT prompt).
  Future<void> refreshNow() async {
    _routeDebounce?.cancel();
    _onRouteChangedImmediate();
  }

  /// Computes resulting [leftDb, rightDb] for UI readout (e.g. L -12.0 dB • R +3.0 dB).
  static (double leftDb, double rightDb) computeDisplayPerEarDb(double balanceDb, double makeupDb) {
    final bal = balanceDb.clamp(-maxLimitDb, maxLimitDb);
    final mk = makeupDb.clamp(0.0, 3.0);
    final leftDb = (bal > 0 ? -bal : 0.0) + mk;
    final rightDb = (bal < 0 ? bal : 0.0) + mk;
    return (leftDb, rightDb);
  }

  /// Builds a single replaceable libmpv `af` filter string (`@earbal:lavfi=[pan=stereo|...]`)
  /// matching the mobile DSP chain (Mono -> Balance -> Make-Up).
  ///
  /// Note: `just_audio_media_kit` (`^2.1.0`) keeps its internal `media_kit` `Player`
  /// private, so desktop currently exposes the manual headphone override and UI
  /// gating while keeping this filter builder ready for a direct `media_kit` bridge.
  static String buildDesktopPanFilter({
    required double balanceDb,
    double makeupDb = 0.0,
    bool mono = false,
  }) {
    final (leftDb, rightDb) = computeDisplayPerEarDb(balanceDb, makeupDb);
    final lGain = math.pow(10.0, leftDb / 20.0).toDouble().clamp(0.0, 1.42);
    final rGain = math.pow(10.0, rightDb / 20.0).toDouble().clamp(0.0, 1.42);
    final lStr = lGain.toStringAsFixed(4);
    final rStr = rGain.toStringAsFixed(4);
    if (mono) {
      final lHalf = (lGain * 0.5).toStringAsFixed(4);
      final rHalf = (rGain * 0.5).toStringAsFixed(4);
      return '@earbal:lavfi=[pan=stereo|c0=$lHalf*c0+$lHalf*c1|c1=$rHalf*c0+$rHalf*c1]';
    }
    return '@earbal:lavfi=[pan=stereo|c0=$lStr*c0|c1=$rStr*c1]';
  }

  AudioPlayer? _calibrationPlayer;

  /// Pauses active music playback and loops an alternating L/R calibration WAV
  /// through an isolated `AudioPlayer` so it passes through Ear Balance DSP.
  Future<bool> startCalibrationTone(Uint8List wavBytes) async {
    await stopCalibrationTone();
    try {
      if (audioHandler.playbackState.value.playing) {
        await audioHandler.pause();
      }
    } catch (e) {
      AppLogger.debug('EarBalanceController', 'Pause before calibration notice: $e');
    }

    final player = AudioPlayer(handleInterruptions: false);
    _calibrationPlayer = player;
    try {
      await player.setAudioSource(_MemoryWavAudioSource(wavBytes));
      await player.setLoopMode(LoopMode.one);
      await player.play();
      return true;
    } catch (e) {
      AppLogger.debug('EarBalanceController', 'Calibration tone start failed: $e');
      await stopCalibrationTone();
      return false;
    }
  }

  /// Stops and disposes any active calibration tone player.
  Future<void> stopCalibrationTone() async {
    final player = _calibrationPlayer;
    _calibrationPlayer = null;
    if (player != null) {
      try {
        await player.stop();
      } catch (e) {
        AppLogger.debug('EarBalanceController', 'Calibration stop notice: $e');
      }
      try {
        await player.dispose();
      } catch (e) {
        AppLogger.debug('EarBalanceController', 'Calibration dispose notice: $e');
      }
    }
  }

  void dispose() {
    _routeDebounce?.cancel();
    if (_initialized) {
      DeviceConnectCoordinator.instance.currentDeviceNotifier.removeListener(_onRouteChanged);
      SettingsManager.headphoneOnlyBalanceNotifier.removeListener(_recomputeAndApply);
      SettingsManager.headphoneBalanceDbByDeviceNotifier.removeListener(_recomputeAndApply);
      SettingsManager.bluetoothHeadphoneChoicesNotifier.removeListener(_onRouteChangedImmediate);
      SettingsManager.monoAudioEnabledNotifier.removeListener(_recomputeAndApply);
      SettingsManager.makeupGainDbNotifier.removeListener(_recomputeAndApply);
      SettingsManager.desktopTreatOutputAsHeadphonesNotifier.removeListener(_onRouteChangedImmediate);
    }
    unawaited(stopCalibrationTone().catchError((Object e) {
      AppLogger.debug('EarBalanceController', 'Dispose stop notice: $e');
    }));
    _initialized = false;
  }
}

// ignore: experimental_member_use
class _MemoryWavAudioSource extends StreamAudioSource {
  final Uint8List _bytes;
  _MemoryWavAudioSource(this._bytes);

  @override
  // ignore: experimental_member_use
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final s = start ?? 0;
    final e = end ?? _bytes.length;
    // ignore: experimental_member_use
    return StreamAudioResponse(
      sourceLength: _bytes.length,
      contentLength: e - s,
      offset: s,
      stream: Stream.value(_bytes.sublist(s, e)),
      contentType: 'audio/wav',
    );
  }
}
