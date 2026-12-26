import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../logic/acoustic_chirp_calibrator.dart';
import '../services/platform/app_logger.dart';

ChirpCalibrationResult _runEstimateLagInIsolate(Map<String, dynamic> args) {
  return AcousticChirpCalibrator.estimateLagMs(
    recorded: args['recorded'] as List<double>,
    reference: args['reference'] as List<double>,
    sampleRate: args['sampleRate'] as int,
  );
}

/// Platform wrapper for native Android acoustic chirp calibration and
/// precision `elapsedRealtimeNanos`-anchored start timers.
///
/// Returns safe null/false defaults on unsupported platforms and unit tests.
class PartyAcousticPlatform {
  static const MethodChannel _channel =
      MethodChannel('com.tamilgaming.paatupadava/party_acoustic');

  static Future<bool> hasMicPermission() async {
    try {
      return await _channel.invokeMethod<bool>('hasMicPermission') ?? false;
    } catch (e) {
      AppLogger.debug('PartyAcousticPlatform', 'hasMicPermission unavailable: $e');
      return false;
    }
  }

  static Future<bool> requestMicPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestMicPermission') ?? false;
    } catch (e) {
      AppLogger.debug('PartyAcousticPlatform', 'requestMicPermission unavailable: $e');
      return false;
    }
  }

  static Future<int?> playChirp({
    required List<double> samples,
    int sampleRate = AcousticChirpCalibrator.defaultSampleRate,
  }) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'playChirp',
        {'samples': samples, 'sampleRate': sampleRate},
      );
      return (res?['playedAtEpochMs'] as num?)?.toInt();
    } catch (e) {
      AppLogger.debug('PartyAcousticPlatform', 'playChirp unavailable: $e');
      return null;
    }
  }

  static Future<List<double>?> recordChirpWindow({
    int durationMs = 600,
    int sampleRate = AcousticChirpCalibrator.defaultSampleRate,
  }) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'recordChirpWindow',
        {'durationMs': durationMs, 'sampleRate': sampleRate},
      );
      final raw = res?['samples'] as List<dynamic>?;
      if (raw == null || raw.isEmpty) return null;
      return raw.map((e) => (e as num).toDouble()).toList(growable: false);
    } catch (e) {
      AppLogger.debug('PartyAcousticPlatform', 'recordChirpWindow unavailable: $e');
      return null;
    }
  }

  /// Schedules a precision native callback after [delayMs].
  /// Returns measured jitter in ms relative to target `elapsedRealtimeNanos`.
  static Future<double?> scheduleNativeStart(int delayMs) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'scheduleNativeStart',
        {'delayMs': delayMs},
      );
      return (res?['jitterMs'] as num?)?.toDouble();
    } catch (e) {
      AppLogger.debug('PartyAcousticPlatform', 'scheduleNativeStart unavailable: $e');
      return null;
    }
  }

  static Future<void> cancelScheduledStart() async {
    try {
      await _channel.invokeMethod<void>('cancelScheduledStart');
    } catch (_) {}
  }

  /// Records a chirp window and estimates speaker-to-mic lag.
  /// Retries once on [ChirpCalibrationStatus.clipped] or
  /// [ChirpCalibrationStatus.tooNoisy], then returns the final result so UI
  /// can fall back cleanly to manual latency sliders.
  static Future<ChirpCalibrationResult> calibrateWithRetry({
    required List<double> referenceChirp,
    Future<List<double>?> Function()? recordFn,
    bool Function()? isCancelled,
    int sampleRate = AcousticChirpCalibrator.defaultSampleRate,
    int durationMs = 600,
  }) async {
    final recorder = recordFn ??
        () => recordChirpWindow(durationMs: durationMs, sampleRate: sampleRate);

    ChirpCalibrationResult last = const ChirpCalibrationResult(
      status: ChirpCalibrationStatus.tooShort,
    );
    for (int attempt = 0; attempt < 2; attempt++) {
      if (isCancelled?.call() == true) {
        return last;
      }
      final samples = await recorder();
      if (samples == null || samples.isEmpty) {
        return const ChirpCalibrationResult(
          status: ChirpCalibrationStatus.tooShort,
        );
      }
      last = await compute(_runEstimateLagInIsolate, {
        'recorded': samples,
        'reference': referenceChirp,
        'sampleRate': sampleRate,
      });
      if (last.isValid) return last;
    }
    return last;
  }
}
