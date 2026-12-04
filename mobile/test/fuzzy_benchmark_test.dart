import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/search/dart_fuzzy_engine.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_engine_interface.dart';
import 'package:paatu_padava_mobile/services/search/rust_fuzzy_engine.dart';

void main() {
  test('benchmarks DartFuzzyEngine (and RustFuzzyEngine when REQUIRE_RUST_CORE=1)',
      timeout: const Timeout(Duration(minutes: 2)), () async {
    const catalogSize = 5000;
    final entries = List<FuzzyCatalogEntry>.generate(
      catalogSize,
      (i) => FuzzyCatalogEntry(
        id: 'track_$i',
        text: i % 5 == 0
            ? 'Why This Kolaveri Di Anirudh Ravichander Track $i'
            : (i % 3 == 0
                ? 'Munbe Vaa En Anbe Vaa AR Rahman Track $i'
                : 'Blinding Lights After Hours Mix Track $i'),
        weight: 1.0,
      ),
    );
    const queries = [
      'kolaveri',
      'anirud',
      'munbe va',
      'blindng lights',
      'rahman',
      'track 4999',
    ];

    final dartEngine = DartFuzzyEngine();
    await dartEngine.init();
    final dartBuildSw = Stopwatch()..start();
    final dartCount = await dartEngine.buildIndex(entries);
    dartBuildSw.stop();
    expect(dartCount, equals(catalogSize));

    final dartSearchSw = Stopwatch()..start();
    for (int r = 0; r < 50; r++) {
      for (final q in queries) {
        dartEngine.search(q, limit: 10);
      }
    }
    dartSearchSw.stop();

    final totalQueries = 50 * queries.length;
    final dartAvgUs = dartSearchSw.elapsedMicroseconds / totalQueries;
    // ignore: avoid_print
    print('[BENCHMARK] DartFuzzyEngine ($catalogSize entries): build=${dartBuildSw.elapsedMilliseconds}ms, '
        '$totalQueries queries=${dartSearchSw.elapsedMilliseconds}ms (avg ${dartAvgUs.toStringAsFixed(1)} us/query)');

    if (Platform.environment['REQUIRE_RUST_CORE'] == '1') {
      final rustEngine = RustFuzzyEngine();
      final ok = await rustEngine.init();
      expect(ok, isTrue);

      final rustBuildSw = Stopwatch()..start();
      final rustCount = await rustEngine.buildIndex(entries);
      rustBuildSw.stop();
      expect(rustCount, equals(catalogSize));

      final rustSearchSw = Stopwatch()..start();
      for (int r = 0; r < 50; r++) {
        for (final q in queries) {
          rustEngine.search(q, limit: 10);
        }
      }
      rustSearchSw.stop();

      final rustAvgUs = rustSearchSw.elapsedMicroseconds / totalQueries;
      final buildSpeedup = dartBuildSw.elapsedMicroseconds / rustBuildSw.elapsedMicroseconds.clamp(1, 1 << 30);
      final searchSpeedup = dartSearchSw.elapsedMicroseconds / rustSearchSw.elapsedMicroseconds.clamp(1, 1 << 30);
      // ignore: avoid_print
      print('[BENCHMARK] RustFuzzyEngine ($catalogSize entries): build=${rustBuildSw.elapsedMilliseconds}ms, '
          '$totalQueries queries=${rustSearchSw.elapsedMilliseconds}ms (avg ${rustAvgUs.toStringAsFixed(1)} us/query)');
      // ignore: avoid_print
      print('[BENCHMARK] Speedup: build=${buildSpeedup.toStringAsFixed(2)}x, search=${searchSpeedup.toStringAsFixed(2)}x');
    } else {
      // ignore: avoid_print
      print('[BENCHMARK] RustFuzzyEngine skipped locally (no compiled rust_core.dll; set REQUIRE_RUST_CORE=1 in CI).');
    }
  });
}
