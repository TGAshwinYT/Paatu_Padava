import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_search_service.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_engine_router.dart';

void main() {
  final requireRust = Platform.environment['REQUIRE_RUST_CORE'] == '1';

  test(
    'loads real rust_core library and performs live FFI fuzzy search',
    () async {
      FuzzySearchService.useRustEngine = true;
      await FuzzySearchService.ensureInitializedAsync();
      await FuzzyEngineRouter.flushPendingSyncForTest();

      expect(FuzzySearchService.activeEngineName, equals('rust'));

      final typo = FuzzySearchService.findCorrection('anirud');
      expect(typo, isNotNull);
      expect(typo!.corrected.toLowerCase(), contains('anirudh'));

      FuzzySearchService.registerCandidates(['பொன்னியின் செல்வன்']);
      await FuzzyEngineRouter.flushPendingSyncForTest();
      final tamilHits = FuzzyEngineRouter.search('செல்வன்', limit: 3);
      expect(tamilHits, isNotEmpty);
      expect(tamilHits.first.id, equals('பொன்னியின் செல்வன்'));
    },
    skip: requireRust
        ? false
        : 'Skipped locally without compiled rust_core; set REQUIRE_RUST_CORE=1 in CI.',
  );
}
