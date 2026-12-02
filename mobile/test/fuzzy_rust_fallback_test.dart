import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/fuzzy_search_service.dart';
import 'package:paatu_padava_mobile/services/search/dart_fuzzy_engine.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_engine_interface.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_engine_router.dart';

void main() {
  group('FuzzySearchService Rust -> Dart Fallback', () {
    test('falls back silently to DartFuzzyEngine when native lib is absent', () async {
      FuzzySearchService.useRustEngine = true;
      await FuzzySearchService.ensureInitializedAsync();

      expect(FuzzySearchService.activeEngineName, equals('dart'));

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
  });
}
