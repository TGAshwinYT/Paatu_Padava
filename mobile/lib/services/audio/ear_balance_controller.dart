import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../platform/audio_platform.dart';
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

  void dispose() {
    _routeDebounce?.cancel();
    _initialized = false;
  }
}
