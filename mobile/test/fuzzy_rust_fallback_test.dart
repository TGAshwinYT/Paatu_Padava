import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_search_service.dart';
import 'package:paatu_padava_mobile/services/search/dart_fuzzy_engine.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_engine_interface.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_engine_router.dart';

void main() {
  group('FuzzySearchService Rust -> Dart Fallback', () {
    test('uses Rust when native lib is present or falls back silently to Dart', () async {
      FuzzySearchService.useRustEngine = true;
      await FuzzySearchService.ensureInitializedAsync();
      await FuzzyEngineRouter.flushPendingSyncForTest();

      final rustCoreDir = Directory('rust_core').existsSync()
          ? Directory('rust_core')
          : Directory('../rust_core');
      final releaseDir = '${rustCoreDir.path}/target/release';
      final hasLocalBuiltLib =
          File('$releaseDir/librust_core.so').existsSync() ||
          File('$releaseDir/librust_core.dylib').existsSync() ||
          File('$releaseDir/rust_core.dll').existsSync();

      if (!hasLocalBuiltLib) {
        expect(FuzzySearchService.activeEngineName, equals('dart'));
      } else {
        expect(FuzzySearchService.activeEngineName, equals('rust'));
      }

      final correction = FuzzySearchService.findCorrection('anirud');
      expect(correction, isNotNull);
      expect(correction!.corrected.toLowerCase(), contains('anirudh'));
    });

    test('respects useRustEngine = false toggle', () async {
      FuzzySearchService.useRustEngine = false;
      final engine = await FuzzyEngineRouter.init();
      expect(engine.name, equals('dart'));
      expect(FuzzySearchService.activeEngineName, equals('dart'));

      final correction = FuzzySearchService.findCorrection('vasegara');
      expect(correction, isNotNull);
      expect(correction!.corrected.toLowerCase(), contains('vaseegara'));

      FuzzySearchService.useRustEngine = true;
    });

    test('DartFuzzyEngine builds index and ranks typo queries', () async {
      final engine = DartFuzzyEngine();
      await engine.init();
      final count = await engine.buildIndex(const [
        FuzzyCatalogEntry(id: '1', text: 'Anirudh Ravichander'),
        FuzzyCatalogEntry(id: '2', text: 'A.R. Rahman'),
        FuzzyCatalogEntry(id: '3', text: 'Hukum'),
      ]);
      expect(count, equals(3));

      final hits = engine.search('aniruhd', limit: 3);
      expect(hits, isNotEmpty);
      expect(hits.first.id, equals('1'));
    });

    test('overlapping rebuildIndex calls serialize cleanly and fall back when Rust index not ready', () async {
      FuzzyEngineRouter.rebuildIndex(['First Term']);
      FuzzyEngineRouter.rebuildIndex(['Second Term', 'Anirudh Ravichander']);
      await FuzzyEngineRouter.flushPendingSyncForTest();

      final hits = FuzzyEngineRouter.search('anirud', limit: 3);
      expect(hits, isNotEmpty);
      expect(hits.first.id.toLowerCase(), contains('anirudh'));
    });
  });
}
