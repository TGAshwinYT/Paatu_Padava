import 'package:flutter/foundation.dart';

import '../../src/rust/api.dart';
import '../../src/rust/frb_generated.dart';
import '../app_logger.dart';

/// Adapter for the pure-Rust DSP pipeline (`rust_core/src/dsp/`).
///
/// Defaults [useRustDsp] to `false` on Android so `AudioDspBridge.kt` remains
/// the active hardware DSP path, and `true` on non-Android/Desktop targets with
/// automatic fallback if the native library is unavailable.
class RustDspService {
  RustDspService._();

  static bool? _overrideUseRustDsp;
  static bool _initAttempted = false;
  static bool _available = false;
  static bool _warningLogged = false;

  static bool get useRustDsp =>
      _overrideUseRustDsp ?? (defaultTargetPlatform != TargetPlatform.android);

  static set useRustDsp(bool value) {
    _overrideUseRustDsp = value;
  }

  @visibleForTesting
  static void resetForTest() {
    _overrideUseRustDsp = null;
    _initAttempted = false;
    _available = false;
    _warningLogged = false;
  }

  static bool get isAvailable => _available;

  static Future<bool> ensureInitialized() async {
    if (!useRustDsp) return false;
    if (_initAttempted) return _available;
    _initAttempted = true;
    try {
      await RustLib.init();
      _available = true;
    } catch (e) {
      _available = false;
      if (!_warningLogged) {
        _warningLogged = true;
        AppLogger.log(
          'RustDspService',
          'Rust DSP unavailable ($e); keeping native/EQ fallback.',
        );
      }
    }
    return _available;
  }

  static Future<void> setEqGains(List<double> gainsDb) async {
    if (!await ensureInitialized()) return;
    try {
      dspSetEqGains(gainsDb: gainsDb);
    } catch (e) {
      AppLogger.log('RustDspService', 'dspSetEqGains failed: $e');
    }
  }

  static Future<void> setKaraokeStrength(double strength) async {
    if (!await ensureInitialized()) return;
    try {
      dspSetKaraokeStrength(strength: strength.clamp(0.0, 1.0));
    } catch (e) {
      AppLogger.log('RustDspService', 'dspSetKaraokeStrength failed: $e');
    }
  }

  static Future<void> setPreampDb(double preampDb) async {
    if (!await ensureInitialized()) return;
    try {
      dspSetPreampDb(preampDb: preampDb);
    } catch (e) {
      AppLogger.log('RustDspService', 'dspSetPreampDb failed: $e');
    }
  }

  static Future<List<double>> processInterleavedF32(
    List<double> samples, {
    int sampleRate = 44100,
  }) async {
    if (!await ensureInitialized()) return samples;
    try {
      return dspProcessInterleavedF32(samples: samples, sampleRate: sampleRate);
    } catch (e) {
      AppLogger.log('RustDspService', 'dspProcessInterleavedF32 failed: $e');
      return samples;
    }
  }
}
