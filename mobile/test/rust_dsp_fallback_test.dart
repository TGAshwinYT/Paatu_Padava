import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/dsp/rust_dsp_service.dart';
import 'package:paatu_padava_mobile/services/equalizer_service.dart';

void main() {
  setUp(() {
    RustDspService.resetForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  group('RustDspService & EqualizerService integration', () {
    test('defaults useRustDsp to false on Android and true on Desktop', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(EqualizerService.useRustDsp, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(EqualizerService.useRustDsp, isTrue);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(EqualizerService.useRustDsp, isTrue);
    });

    test('falls back safely when native rust_core library is missing', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(EqualizerService.useRustDsp, isTrue);

      final ready = await RustDspService.ensureInitialized();
      expect(ready, isFalse);
      expect(RustDspService.isAvailable, isFalse);

      await EqualizerService.setVocalAttenuation(0.75);
      await EqualizerService.applyCurrentBands();

      final input = <double>[0.25, -0.25, 0.5, -0.5];
      final output = await RustDspService.processInterleavedF32(input);
      expect(output, equals(input));
    });

    test('respects explicit useRustDsp toggle', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(EqualizerService.useRustDsp, isFalse);
      EqualizerService.useRustDsp = true;
      expect(EqualizerService.useRustDsp, isTrue);
      EqualizerService.useRustDsp = false;
      expect(EqualizerService.useRustDsp, isFalse);
    });
  });
}
