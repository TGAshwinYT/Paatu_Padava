import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/logic/acoustic_chirp_calibrator.dart';

void main() {
  group('AcousticChirpCalibrator', () {
    const sampleRate = 8000; // fast deterministic unit test rate
    final ref = AcousticChirpCalibrator.generateChirp(
      sampleRate: sampleRate,
      startHz: 600,
      endHz: 2400,
      durationMs: 60,
    );

    for (final targetMs in [0.0, 14.0, 37.5, 120.0]) {
      test('recovers exact ${targetMs}ms lag within 0.5ms', () {
        final lagSamples = (sampleRate * targetMs / 1000.0).round();
        final recorded = List<double>.filled(sampleRate ~/ 2, 0.0);
        final rng = math.Random(42);
        for (int i = 0; i < recorded.length; i++) {
          recorded[i] = (rng.nextDouble() - 0.5) * 0.04;
        }
        for (int j = 0; j < ref.length; j++) {
          recorded[lagSamples + j] += ref[j] * 0.6;
        }

        final result = AcousticChirpCalibrator.estimateLagMs(
          recorded: recorded,
          reference: ref,
          sampleRate: sampleRate,
          maxLagMs: 250,
        );
        expect(result.isValid, isTrue);
        expect(result.lagMs, isNotNull);
        expect((result.lagMs! - targetMs).abs(), lessThan(0.5));
      });
    }

    test('rejects clipped recordings', () {
      final recorded = List<double>.filled(sampleRate ~/ 4, 1.0);
      final result = AcousticChirpCalibrator.estimateLagMs(
        recorded: recorded,
        reference: ref,
        sampleRate: sampleRate,
      );
      expect(result.status, ChirpCalibrationStatus.clipped);
      expect(result.isValid, isFalse);
    });

    test('rejects pure noise with no clear peak', () {
      final rng = math.Random(7);
      final recorded = List<double>.generate(
        sampleRate ~/ 2,
        (_) => (rng.nextDouble() - 0.5) * 0.2,
      );
      final result = AcousticChirpCalibrator.estimateLagMs(
        recorded: recorded,
        reference: ref,
        sampleRate: sampleRate,
      );
      expect(result.status, ChirpCalibrationStatus.tooNoisy);
      expect(result.isValid, isFalse);
    });
  });
}
