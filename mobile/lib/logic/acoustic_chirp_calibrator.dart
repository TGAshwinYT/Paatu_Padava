import 'dart:math' as math;
import 'dart:typed_data';

/// Outcome of analyzing a recorded acoustic calibration chirp.
enum ChirpCalibrationStatus {
  ok,
  clipped,
  tooNoisy,
  tooShort,
}

class ChirpCalibrationResult {
  final ChirpCalibrationStatus status;
  final double? lagMs;
  final double peakRatio;

  const ChirpCalibrationResult({
    required this.status,
    this.lagMs,
    this.peakRatio = 0.0,
  });

  bool get isValid => status == ChirpCalibrationStatus.ok && lagMs != null;
}

/// Pure-Dart acoustic chirp generator and cross-correlation lag estimator.
///
/// Designed for Phase 2 Same Room calibration:
/// - Generates a Hann-windowed linear sine sweep (default 1.2 kHz -> 4.8 kHz, 60 ms).
/// - Rejects clipped recordings (>= 2% samples at |s| >= 0.99).
/// - Rejects noisy / unclear peaks using peak-to-RMS ratio (confidence gate).
class AcousticChirpCalibrator {
  static const int defaultSampleRate = 48000;
  static const double defaultStartHz = 1200.0;
  static const double defaultEndHz = 4800.0;
  static const int defaultDurationMs = 60;

  /// Generates a normalized [-1.0, 1.0] Hann-windowed linear sine chirp.
  static Float32List generateChirp({
    int sampleRate = defaultSampleRate,
    double startHz = defaultStartHz,
    double endHz = defaultEndHz,
    int durationMs = defaultDurationMs,
    double amplitude = 0.8,
  }) {
    final count = (sampleRate * durationMs / 1000.0).round();
    final out = Float32List(count);
    final durationSec = count / sampleRate;
    final k = (endHz - startHz) / durationSec;
    for (int i = 0; i < count; i++) {
      final t = i / sampleRate;
      final phase = 2.0 * math.pi * (startHz * t + 0.5 * k * t * t);
      final window = 0.5 * (1.0 - math.cos(2.0 * math.pi * i / (count - 1)));
      out[i] = (amplitude * window * math.sin(phase));
    }
    return out;
  }

  /// Estimates the lag in milliseconds where [reference] best aligns inside
  /// [recorded]. Searches up to [maxLagMs] (default 350 ms).
  static ChirpCalibrationResult estimateLagMs({
    required List<double> recorded,
    required List<double> reference,
    int sampleRate = defaultSampleRate,
    int maxLagMs = 350,
    double minPeakRatio = 6.0,
  }) {
    if (recorded.length < reference.length || reference.isEmpty) {
      return const ChirpCalibrationResult(
        status: ChirpCalibrationStatus.tooShort,
      );
    }

    int clippedCount = 0;
    for (int i = 0; i < recorded.length; i++) {
      if (recorded[i].abs() >= 0.99) clippedCount++;
    }
    if (clippedCount / recorded.length >= 0.02) {
      return const ChirpCalibrationResult(
        status: ChirpCalibrationStatus.clipped,
      );
    }

    final maxLagSamples = math.min(
      recorded.length - reference.length,
      (sampleRate * maxLagMs / 1000.0).round(),
    );

    double bestCorr = 0.0;
    int bestLag = 0;
    double sumSq = 0.0;
    final steps = maxLagSamples + 1;

    for (int lag = 0; lag <= maxLagSamples; lag++) {
      double acc = 0.0;
      for (int j = 0; j < reference.length; j++) {
        acc += recorded[lag + j] * reference[j];
      }
      final score = acc.abs();
      sumSq += score * score;
      if (score > bestCorr) {
        bestCorr = score;
        bestLag = lag;
      }
    }

    final rms = math.sqrt(sumSq / steps);
    final peakRatio = rms > 1e-9 ? bestCorr / rms : 0.0;
    if (peakRatio < minPeakRatio) {
      return ChirpCalibrationResult(
        status: ChirpCalibrationStatus.tooNoisy,
        peakRatio: peakRatio,
      );
    }

    final lagMs = bestLag * 1000.0 / sampleRate;
    return ChirpCalibrationResult(
      status: ChirpCalibrationStatus.ok,
      lagMs: lagMs,
      peakRatio: peakRatio,
    );
  }
}
