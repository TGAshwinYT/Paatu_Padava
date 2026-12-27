import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'ear_balance_controller.dart';
import '../../platform/audio_platform.dart';
import '../storage/settings_manager.dart';

import 'package:paatu_padava_mobile/services/platform/app_logger.dart';

class EqualizerService {
  static const MethodChannel _channel = MethodChannel('com.tamilgaming.paatupadava/equalizer');

  static int? _activeSessionId;
  static StreamSubscription<int?>? _sessionSub;
  static bool _isBound = false;
  static bool _useMediaKitFilter = false;
  static bool _isDspAvailable = false;
  static bool _nativeBassBoostSupported = false;
  static bool _nativeVirtualizerSupported = false;
  static int _hardwareBandCount = 5;

  static int? get activeSessionId => _activeSessionId;
  static bool get isBound => _isBound;
  static bool get isDspAvailable => _isDspAvailable;
  static int get hardwareBandCount => _hardwareBandCount;
  static final ValueNotifier<bool> isDspActiveNotifier = ValueNotifier<bool>(false);

  static double _vocalAttenuation = 0.0;
  static double get vocalAttenuation => _vocalAttenuation;
  static Timer? _throttleTimer;
  static Timer? _vocalIpcThrottleTimer;
  static double? _pendingVocalDspValue;
  static const Duration _fxThrottleDuration = Duration(milliseconds: 45);
  static Timer? _bassIpcThrottleTimer;
  static int? _pendingBassStrength;
  static int? _lastSentBassStrength;
  static Timer? _virtIpcThrottleTimer;
  static int? _pendingVirtStrength;
  static int? _lastSentVirtStrength;
  static Timer? _bandsIpcThrottleTimer;
  static bool _bandsFlushPending = false;

  static VoidCallback? _eqBandsListener;
  static VoidCallback? _bassBoostListener;
  static VoidCallback? _virtualizerListener;
  static VoidCallback? _stereoBalanceListener;

  static void _ensureSettingsListeners() {
    if (_eqBandsListener == null) {
      _eqBandsListener = () {
        applyCurrentBands();
      };
      SettingsManager.eqBandsNotifier.addListener(_eqBandsListener!);
    }
    if (_bassBoostListener == null) {
      _bassBoostListener = () {
        applyBassBoost();
      };
      SettingsManager.bassBoostNotifier.addListener(_bassBoostListener!);
    }
    if (_virtualizerListener == null) {
      _virtualizerListener = () {
        applyVirtualizer();
      };
      SettingsManager.virtualizerNotifier.addListener(_virtualizerListener!);
    }
  }

  /// Binds EqualizerService to libmpv's `af` audio filter on MediaKit platforms.
  static void bindMediaKit() {
    _useMediaKitFilter = true;
    _isBound = true;
    _hardwareBandCount = 10;
    _ensureSettingsListeners();
    EarBalanceController.instance.init();
    applyCurrentBands();
  }

  /// Builds an mpv/FFmpeg `af` filter string for 10-band EQ. Returns `''` when flat.
  static String buildMpvAudioFilter(List<double> bands) {
    final filters = <String>[];
    final count = math.min(bands.length, referenceFrequencies10.length);
    for (int i = 0; i < count; i++) {
      final gain = bands[i];
      if (gain.abs() < 0.05) continue;
      final freq = referenceFrequencies10[i].toInt();
      filters.add('equalizer=f=$freq:t=o:w=1.0:g=${gain.toStringAsFixed(2)}');
    }
    return filters.join(',');
  }

  /// Initializes equalizer service and binds to the player's Android Audio Session ID.
  /// Documented as an app-lifetime singleton tied to the active audio player session.
  static void bindToPlayerSession(Stream<int?> sessionIdStream, {int? initialSessionId}) {
    _useMediaKitFilter = false;
    if (initialSessionId != null && initialSessionId != 0 && initialSessionId != _activeSessionId) {
      _activeSessionId = initialSessionId;
      setAudioSessionId(initialSessionId);
    }

    _sessionSub?.cancel();
    _sessionSub = sessionIdStream.listen((sessionId) {
      if (sessionId != null && sessionId != 0 && sessionId != _activeSessionId) {
        _activeSessionId = sessionId;
        setAudioSessionId(sessionId);
      }
    });

    _ensureSettingsListeners();
    EarBalanceController.instance.init();
  }

  static int? _lastBoundSessionId;

  /// Sets the native AudioSessionId
  static Future<void> setAudioSessionId(int? sessionId) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (sessionId == null || sessionId == 0) {
      _activeSessionId = null;
      _lastBoundSessionId = null;
      _isBound = false;
      return;
    }
    if (_lastBoundSessionId == sessionId && _isBound) return;
    _lastBoundSessionId = sessionId;

    try {
      _activeSessionId = sessionId;
      await _channel.invokeMethod('setAudioSessionId', {'sessionId': sessionId});
      _isBound = true;
      final results = await Future.wait([
        AudioPlatform.getDspStatus(),
        AudioPlatform.getBandCount(),
      ]);
      final dspStatus = results[0] as Map<String, dynamic>;
      _isDspAvailable = dspStatus['attached'] == true;
      _nativeBassBoostSupported = dspStatus['bassBoostSupported'] == true;
      _nativeVirtualizerSupported = dspStatus['virtualizerSupported'] == true;
      _lastSentBassStrength = null;
      _lastSentVirtStrength = null;
      _hardwareBandCount = results[1] as int;
      debugPrint('[EqualizerService] Bound to Android AudioSession: $sessionId (DSP: $_isDspAvailable, bands: $_hardwareBandCount)');

      if (_isDspAvailable && _vocalAttenuation > 0.0) {
        await AudioPlatform.setVocalCancellation(_vocalAttenuation);
        isDspActiveNotifier.value = true;
      }

      await EarBalanceController.instance.refreshNow();

      final isNeutral = SettingsManager.bassBoost == 0.0 &&
          SettingsManager.virtualizer == 0.0 &&
          _vocalAttenuation == 0.0 &&
          SettingsManager.eqBands.every((b) => b == 0.0);

      if (!isNeutral) {
        await Future.wait([
          if (SettingsManager.bassBoost > 0.0)
            _sendBassBoostNow((SettingsManager.bassBoost * 1000).round()),
          if (SettingsManager.virtualizer > 0.0)
            _sendVirtualizerNow((SettingsManager.virtualizer * 1000).round()),
          _sendCurrentBandsNow(),
        ]);
      }
    } catch (e) {
      debugPrint('[EqualizerService] setAudioSessionId error: $e');
    }
  }

  static const List<double> referenceFrequencies = [60.0, 230.0, 910.0, 3600.0, 14000.0];
  static const List<double> referenceFrequencies10 = [
    31.0,
    62.0,
    125.0,
    250.0,
    500.0,
    1000.0,
    2000.0,
    4000.0,
    8000.0,
    16000.0,
  ];

  /// Interpolates a source band gain curve (e.g. 5-band or 10-band reference) onto N hardware bands
  /// using logarithmic frequency interpolation across the audio spectrum.
  static List<double> interpolateBands(List<double> sourceBands, int targetCount) {
    if (sourceBands.isEmpty) return List.filled(targetCount > 0 ? targetCount : 0, 0.0);
    if (targetCount <= 0) return const [];
    if (sourceBands.length == targetCount) return List<double>.from(sourceBands);
    if (sourceBands.length == 1) return List.filled(targetCount, sourceBands.first);

    final refFreqs = sourceBands.length == 10 ? referenceFrequencies10 : referenceFrequencies;
    final logRef = refFreqs.map((f) => math.log(f) / math.ln10).toList();
    final minLog = logRef.first;
    final maxLog = logRef.last;

    final result = List<double>.filled(targetCount, 0.0);
    for (int i = 0; i < targetCount; i++) {
      final targetLog = targetCount == 1
          ? minLog
          : minLog + (i / (targetCount - 1)) * (maxLog - minLog);

      if (targetLog <= logRef.first) {
        result[i] = sourceBands.first;
      } else if (targetLog >= logRef.last) {
        result[i] = sourceBands.last;
      } else {
        int seg = 0;
        for (int s = 0; s < logRef.length - 1; s++) {
          if (targetLog <= logRef[s + 1]) {
            seg = s;
            break;
          }
        }
        final fraction = (targetLog - logRef[seg]) / (logRef[seg + 1] - logRef[seg]);
        final gainA = seg < sourceBands.length ? sourceBands[seg] : sourceBands.last;
        final gainB = (seg + 1) < sourceBands.length ? sourceBands[seg + 1] : sourceBands.last;
        result[i] = gainA + fraction * (gainB - gainA);
      }
    }
    return result;
  }

  /// Calculates effective acoustic frequency bands (-10.0 to +10.0 dB) incorporating
  /// baseline EQ, bass boost (+0..5 dB), 3D virtualizer, and vocal notch filtering.
  static List<double> calculateEffectiveBands({
    required List<double> baseBands,
    double bassBoost = 0.0,
    double virtualizer = 0.0,
    double vocalAttenuation = 0.0,
  }) {
    final effectiveBands = List<double>.from(baseBands);
    if (effectiveBands.length == 10) {
      // 1. Bass boost acoustic curve with anti-clipping headroom & mud cut
      final b = bassBoost.clamp(0.0, 1.0);
      if (b > 0.0) {
        effectiveBands[0] = (effectiveBands[0] + (b * 5.5)).clamp(-10.0, 10.0); // 31 Hz sub-bass
        effectiveBands[1] = (effectiveBands[1] + (b * 4.5)).clamp(-10.0, 10.0); // 62 Hz punch
        effectiveBands[2] = (effectiveBands[2] + (b * 2.0)).clamp(-10.0, 10.0); // 125 Hz warmth
        effectiveBands[3] = (effectiveBands[3] - (b * 1.5)).clamp(-10.0, 10.0); // 250 Hz mud cut
        effectiveBands[4] = (effectiveBands[4] - (b * 1.0)).clamp(-10.0, 10.0); // 500 Hz boxiness cut
        // Slight headroom attenuation on upper bands to prevent digital clipping
        final headroom = b * 1.0;
        for (int i = 5; i < 10; i++) {
          effectiveBands[i] = (effectiveBands[i] - headroom).clamp(-10.0, 10.0);
        }
      }

      // 2. 3D Spatial virtualizer headphone soundstage curve
      final v = virtualizer.clamp(0.0, 1.0);
      if (v > 0.0) {
        effectiveBands[2] = (effectiveBands[2] + (v * 1.0)).clamp(-10.0, 10.0); // 125 Hz body
        effectiveBands[6] = (effectiveBands[6] - (v * 1.2)).clamp(-10.0, 10.0); // 2 kHz ear-canal dip
        effectiveBands[7] = (effectiveBands[7] + (v * 1.8)).clamp(-10.0, 10.0); // 4 kHz presence
        effectiveBands[8] = (effectiveBands[8] + (v * 2.8)).clamp(-10.0, 10.0); // 8 kHz width
        effectiveBands[9] = (effectiveBands[9] + (v * 3.5)).clamp(-10.0, 10.0); // 16 kHz air
      }

      // 3. Real-time vocal formant notch attenuation with dynamic loudness compensation
      if (vocalAttenuation > 0.0) {
        final clampedVocal = vocalAttenuation.clamp(0.0, 1.0);
        effectiveBands[1] = (effectiveBands[1] + (clampedVocal * 3.5)).clamp(-10.0, 10.0); // 62 Hz kick
        effectiveBands[3] = (effectiveBands[3] - (clampedVocal * 2.0)).clamp(-10.0, 10.0); // 250 Hz chest
        effectiveBands[4] = (effectiveBands[4] - (clampedVocal * 5.0)).clamp(-10.0, 10.0); // 500 Hz formant
        effectiveBands[5] = (effectiveBands[5] - (clampedVocal * 8.0)).clamp(-10.0, 10.0); // 1 kHz core vocal
        effectiveBands[6] = (effectiveBands[6] - (clampedVocal * 7.0)).clamp(-10.0, 10.0); // 2 kHz upper vocal
        effectiveBands[7] = (effectiveBands[7] - (clampedVocal * 4.5)).clamp(-10.0, 10.0); // 4 kHz sibilance
        effectiveBands[9] = (effectiveBands[9] + (clampedVocal * 2.5)).clamp(-10.0, 10.0); // 16 kHz shimmer
      }
    } else if (effectiveBands.length >= 5) {
      // 1. Bass boost acoustic curve
      effectiveBands[0] = (effectiveBands[0] + (bassBoost * 5.0)).clamp(-10.0, 10.0);
      effectiveBands[1] = (effectiveBands[1] + (bassBoost * 3.0)).clamp(-10.0, 10.0);

      // 2. Spatial virtualizer presence
      effectiveBands[3] = (effectiveBands[3] + (virtualizer * 2.5)).clamp(-10.0, 10.0);
      effectiveBands[4] = (effectiveBands[4] + (virtualizer * 3.5)).clamp(-10.0, 10.0);

      // 3. Real-time vocal formant notch attenuation with dynamic loudness compensation
      if (vocalAttenuation > 0.0) {
        final clampedVocal = vocalAttenuation.clamp(0.0, 1.0);
        // Band 2 (~910 Hz): Core vocal formant notch
        effectiveBands[2] = (effectiveBands[2] - (clampedVocal * 8.0)).clamp(-10.0, 10.0);
        // Band 3 (~3.6 kHz): Vocal presence and consonant friction notch
        effectiveBands[3] = (effectiveBands[3] - (clampedVocal * 5.0)).clamp(-10.0, 10.0);
        // Band 1 (~230 Hz): Lower chest resonance attenuation (subtle to preserve rhythm chords)
        effectiveBands[1] = (effectiveBands[1] - (clampedVocal * 2.0)).clamp(-10.0, 10.0);
        // Band 0 (~60 Hz): Sub-bass / kick compensation to maintain rhythm power
        effectiveBands[0] = (effectiveBands[0] + (clampedVocal * 3.5)).clamp(-10.0, 10.0);
        // Band 4 (~14 kHz): Air & shimmer preservation
        effectiveBands[4] = (effectiveBands[4] + (clampedVocal * 2.5)).clamp(-10.0, 10.0);
      }
    }
    return effectiveBands;
  }

  /// Refreshes DSP availability and re-applies vocal cancellation if active.
  static Future<bool> refreshDspStatus() async {
    final status = await AudioPlatform.getDspStatus();
    _isDspAvailable = status['attached'] == true;
    _nativeBassBoostSupported = status['bassBoostSupported'] == true;
    _nativeVirtualizerSupported = status['virtualizerSupported'] == true;
    if (_isDspAvailable && _vocalAttenuation > 0.0) {
      await AudioPlatform.setVocalCancellation(_vocalAttenuation);
      isDspActiveNotifier.value = true;
    } else {
      isDspActiveNotifier.value = false;
    }
    return _isDspAvailable;
  }

  /// Sets the vocal attenuation factor (0.0 = full vocals, 1.0 = full karaoke / vocal suppression).
  /// If native DSP center-channel cancellation is available, routes directly to AudioPlatform
  /// with 30ms throttling and trailing send, preserving clean baseline graphic EQ.
  /// Otherwise, falls back to graphic EQ formant notch attenuation.
  static Future<void> setVocalAttenuation(double factor) async {
    final clamped = factor.clamp(0.0, 1.0);
    _vocalAttenuation = clamped;

    if (_isDspAvailable) {
      isDspActiveNotifier.value = clamped > 0.0;
      if (clamped == 0.0 || clamped == 1.0) {
        _vocalIpcThrottleTimer?.cancel();
        _vocalIpcThrottleTimer = null;
        _pendingVocalDspValue = null;
        await AudioPlatform.setVocalCancellation(clamped);
        return;
      }
      _pendingVocalDspValue = clamped;
      if (_vocalIpcThrottleTimer?.isActive == true) return;
      _vocalIpcThrottleTimer = Timer(const Duration(milliseconds: 30), () {
        final val = _pendingVocalDspValue ?? clamped;
        _pendingVocalDspValue = null;
        AudioPlatform.setVocalCancellation(val);
      });
      return;
    }

    await refreshDspStatus();
    if (_isDspAvailable) {
      isDspActiveNotifier.value = clamped > 0.0;
      await AudioPlatform.setVocalCancellation(clamped);
      return;
    }

    isDspActiveNotifier.value = false;
    if (clamped == 0.0 || clamped == 1.0) {
      _throttleTimer?.cancel();
      await applyCurrentBands();
      return;
    }
    if (_throttleTimer?.isActive == true) return;
    _throttleTimer = Timer(const Duration(milliseconds: 16), () {
      applyCurrentBands();
    });
  }

  /// Converts dB gains (-10.0 to +10.0 dB) to millibels (-1000 to +1000 mB) and sends to native.
  /// Throttled during rapid slider drags to prevent audio HAL clicks/pops and libmpv filter rebuilds.
  static Future<void> applyCurrentBands() async {
    if (!_useMediaKitFilter && defaultTargetPlatform != TargetPlatform.android) return;
    if (!_useMediaKitFilter && (_activeSessionId == null || _activeSessionId == 0)) return;
    if (_bandsIpcThrottleTimer?.isActive == true) {
      _bandsFlushPending = true;
      return;
    }
    _bandsIpcThrottleTimer = Timer(_fxThrottleDuration, () {
      _bandsIpcThrottleTimer = null;
      if (_bandsFlushPending) {
        _bandsFlushPending = false;
        _sendCurrentBandsNow();
      }
    });
    await _sendCurrentBandsNow();
  }

  static Future<void> _sendCurrentBandsNow() async {
    if (_useMediaKitFilter) {
      try {
        final effectiveBands = calculateEffectiveBands(
          baseBands: SettingsManager.eqBands,
          bassBoost: SettingsManager.bassBoost,
          virtualizer: SettingsManager.virtualizer,
          vocalAttenuation: _vocalAttenuation,
        );
        await JustAudioMediaKit.setAudioFilter(buildMpvAudioFilter(effectiveBands));
      } catch (e) {
        debugPrint('[EqualizerService] MediaKit applyCurrentBands error: $e');
      }
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (_activeSessionId == null || _activeSessionId == 0) return;
    try {
      final baseBands = SettingsManager.eqBands;
      final isDsp = isDspActiveNotifier.value;
      // Avoid double-boosting on Android when native BassBoost/Virtualizer effects are active.
      final bassBase = _nativeBassBoostSupported ? 0.0 : SettingsManager.bassBoost;
      final virtBase = _nativeVirtualizerSupported ? 0.0 : SettingsManager.virtualizer;
      final bassBoostRatio = isDsp ? bassBase : (bassBase + (_vocalAttenuation * 0.25)).clamp(0.0, 1.0);
      final virtualizerRatio = isDsp ? virtBase : (virtBase + (_vocalAttenuation * 0.40)).clamp(0.0, 1.0);
      final effectiveVocalAttenuation = isDsp ? 0.0 : _vocalAttenuation;

      final effectiveBands = calculateEffectiveBands(
        baseBands: baseBands,
        bassBoost: bassBoostRatio,
        virtualizer: virtualizerRatio,
        vocalAttenuation: effectiveVocalAttenuation,
      );

      final interpolated = interpolateBands(effectiveBands, _hardwareBandCount);
      final targetBands = interpolated.map((dB) => (dB * 100).round()).toList();
      await _channel.invokeMethod('setAllBands', {'levels': targetBands});
    } catch (e) {
      debugPrint('[EqualizerService] applyCurrentBands error: $e');
    }
  }

  /// Sends bass boost strength (0 to 1000) to native DSP with 45 ms throttling and trailing send.
  static Future<void> applyBassBoost() async {
    if (_useMediaKitFilter) {
      await applyCurrentBands();
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (_activeSessionId == null || _activeSessionId == 0) return;
    final strength = (SettingsManager.bassBoost * 1000).round().clamp(0, 1000);
    if (strength == 0 || strength == 1000) {
      _bassIpcThrottleTimer?.cancel();
      _bassIpcThrottleTimer = null;
      _pendingBassStrength = null;
      await _sendBassBoostNow(strength);
      return;
    }
    _pendingBassStrength = strength;
    if (_bassIpcThrottleTimer?.isActive == true) return;
    _bassIpcThrottleTimer = Timer(_fxThrottleDuration, () {
      _bassIpcThrottleTimer = null;
      final val = _pendingBassStrength;
      _pendingBassStrength = null;
      if (val != null) _sendBassBoostNow(val);
    });
  }

  static Future<void> _sendBassBoostNow(int strength) async {
    if (_lastSentBassStrength == strength) return;
    _lastSentBassStrength = strength;
    try {
      await _channel.invokeMethod('setBassBoostStrength', {'strength': strength});
    } catch (e) {
      _lastSentBassStrength = null;
      debugPrint('[EqualizerService] applyBassBoost error: $e');
    }
  }

  /// Sends virtualizer strength (0 to 1000) to native DSP with 45 ms throttling and trailing send.
  static Future<void> applyVirtualizer() async {
    if (_useMediaKitFilter) {
      await applyCurrentBands();
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (_activeSessionId == null || _activeSessionId == 0) return;
    final strength = (SettingsManager.virtualizer * 1000).round().clamp(0, 1000);
    if (strength == 0 || strength == 1000) {
      _virtIpcThrottleTimer?.cancel();
      _virtIpcThrottleTimer = null;
      _pendingVirtStrength = null;
      await _sendVirtualizerNow(strength);
      return;
    }
    _pendingVirtStrength = strength;
    if (_virtIpcThrottleTimer?.isActive == true) return;
    _virtIpcThrottleTimer = Timer(_fxThrottleDuration, () {
      _virtIpcThrottleTimer = null;
      final val = _pendingVirtStrength;
      _pendingVirtStrength = null;
      if (val != null) _sendVirtualizerNow(val);
    });
  }

  static Future<void> _sendVirtualizerNow(int strength) async {
    if (_lastSentVirtStrength == strength) return;
    _lastSentVirtStrength = strength;
    try {
      await _channel.invokeMethod('setVirtualizerStrength', {'strength': strength});
    } catch (e) {
      _lastSentVirtStrength = null;
      debugPrint('[EqualizerService] applyVirtualizer error: $e');
    }
  }

  /// Sets bass boost level (0.0 to 1.0)
  static Future<void> setBassBoost(double value) async {
    _ensureSettingsListeners();
    await SettingsManager.setBassBoost(value);
  }

  /// Sets virtualizer / spatial audio simulation level (0.0 to 1.0)
  static Future<void> setVirtualizer(double value) async {
    _ensureSettingsListeners();
    await SettingsManager.setVirtualizer(value);
  }

  /// Sets a single band gain and re-interpolates the 10-band UI curve onto hardware bands.
  static Future<void> setBandLevel(int bandIndex, double gainDb) async {
    _ensureSettingsListeners();
    await SettingsManager.setEqBand(bandIndex, gainDb);
  }

  /// Sets a preset and applies all band levels to native DSP
  static Future<void> setPreset(String presetKey) async {
    _ensureSettingsListeners();
    await SettingsManager.setEqPreset(presetKey);
  }

  /// Opens native Android system equalizer panel if available
  static Future<bool> openSystemEqualizer() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    if (_activeSessionId == null || _activeSessionId == 0) return false;
    try {
      final bool? success = await _channel.invokeMethod('openSystemEqualizer', {
        'sessionId': _activeSessionId,
      });
      return success ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Disposes listeners
  static void dispose() {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _vocalIpcThrottleTimer?.cancel();
    _vocalIpcThrottleTimer = null;
    _pendingVocalDspValue = null;
    _bassIpcThrottleTimer?.cancel();
    _bassIpcThrottleTimer = null;
    _pendingBassStrength = null;
    _lastSentBassStrength = null;
    _virtIpcThrottleTimer?.cancel();
    _virtIpcThrottleTimer = null;
    _pendingVirtStrength = null;
    _lastSentVirtStrength = null;
    _bandsIpcThrottleTimer?.cancel();
    _bandsIpcThrottleTimer = null;
    _bandsFlushPending = false;
    _vocalAttenuation = 0.0;
    _isDspAvailable = false;
    _nativeBassBoostSupported = false;
    _nativeVirtualizerSupported = false;
    isDspActiveNotifier.value = false;
    _sessionSub?.cancel();
    _sessionSub = null;
    if (_eqBandsListener != null) {
      SettingsManager.eqBandsNotifier.removeListener(_eqBandsListener!);
      _eqBandsListener = null;
    }
    if (_bassBoostListener != null) {
      SettingsManager.bassBoostNotifier.removeListener(_bassBoostListener!);
      _bassBoostListener = null;
    }
    if (_virtualizerListener != null) {
      SettingsManager.virtualizerNotifier.removeListener(_virtualizerListener!);
      _virtualizerListener = null;
    }
    if (_stereoBalanceListener != null) {
      SettingsManager.stereoBalanceNotifier.removeListener(_stereoBalanceListener!);
      _stereoBalanceListener = null;
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        _channel.invokeMethod('release').catchError((_) => null);
      } catch (e) {
      AppLogger.debug('EqualizerService', 'Handled exception: $e');
    }
    }
  }
}
