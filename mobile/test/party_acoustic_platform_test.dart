import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/logic/acoustic_chirp_calibrator.dart';
import 'package:paatu_padava_mobile/platform/party_acoustic_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PartyAcousticPlatform', () {
    test('returns safe defaults on unit test host without crashing', () async {
      expect(await PartyAcousticPlatform.hasMicPermission(), isFalse);
      expect(await PartyAcousticPlatform.requestMicPermission(), isFalse);
      expect(
        await PartyAcousticPlatform.playChirp(samples: const [0.0, 0.1]),
        isNull,
      );
      expect(await PartyAcousticPlatform.recordChirpWindow(), isNull);
      expect(await PartyAcousticPlatform.scheduleNativeStart(10), isNull);
      await PartyAcousticPlatform.cancelScheduledStart();
    });

    test('calibrateWithRetry retries once on noisy/clipped then returns valid', () async {
      const sr = 8000;
      final ref = AcousticChirpCalibrator.generateChirp(
        sampleRate: sr,
        startHz: 600,
        endHz: 2400,
        durationMs: 60,
      );
      final clean = List<double>.filled(sr ~/ 2, 0.0);
      for (int j = 0; j < ref.length; j++) {
        clean[160 + j] = ref[j] * 0.7;
      }

      int calls = 0;
      final result = await PartyAcousticPlatform.calibrateWithRetry(
        referenceChirp: ref,
        sampleRate: sr,
        recordFn: () async {
          calls++;
          if (calls == 1) {
            return List<double>.filled(sr ~/ 4, 1.0); // clipped first try
          }
          return clean;
        },
      );

      expect(calls, equals(2));
      expect(result.isValid, isTrue);
      expect((result.lagMs! - 20.0).abs(), lessThan(0.5));
    });

    test('calibrateWithRetry respects cancellation immediately', () async {
      int calls = 0;
      final result = await PartyAcousticPlatform.calibrateWithRetry(
        referenceChirp: const [0.1, 0.2],
        isCancelled: () => true,
        recordFn: () async {
          calls++;
          return const [0.1, 0.2];
        },
      );
      expect(calls, equals(0));
      expect(result.isValid, isFalse);
    });
  });
}
