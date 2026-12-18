import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_search_service.dart';
import 'package:paatu_padava_mobile/services/search/fuzzy_engine_router.dart';
import 'package:paatu_padava_mobile/services/search/search_service.dart';
import 'package:paatu_padava_mobile/services/youtube_client.dart';
import 'package:paatu_padava_mobile/ui/widgets/search/search_correction_banner.dart';
import 'package:paatu_padava_mobile/ui/widgets/search/search_active_typing_suggestions.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('paatu_spotify_parity_');
    Hive.init(tempDir.path);
    await SearchClickFeedbackService.init();
  });

  tearDown(() {
    SearchClickFeedbackService.clearForTest();
    CatalogVocabularyService.seedForTest(const []);
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Spotify-Parity Search Upgrades', () {
    test('word-by-word artist+song typo correction fixes mixed queries', () {
      CatalogVocabularyService.seedForTest(const [
        TypeaheadSuggestion(
          id: 'artist_anirudh',
          title: 'Anirudh Ravichander',
          subtitle: 'Artist',
          type: TypeaheadEntityType.artist,
        ),
        TypeaheadSuggestion(
          id: 'song_hukum',
          title: 'Hukum - Thalaivar Alappara',
          subtitle: 'Anirudh Ravichander',
          type: TypeaheadEntityType.song,
        ),
      ]);

      final res = FuzzySearchService.findCorrection('anirudh hukm');
      expect(res, isNotNull);
      expect(res!.corrected.toLowerCase(), 'anirudh hukum');
      expect(res.score, greaterThanOrEqualTo(78));

      // Disabled word-by-word should fall back to whole-phrase only and not produce 'anirudh hukum'
      final wholeOnly = FuzzySearchService.findCorrection('anirudh hukm', allowWordByWord: false);
      expect(wholeOnly?.corrected.toLowerCase(), isNot('anirudh hukum'));
    });

    test('YouTubeClient.parseCompactViewCount parses compact and comma numbers', () {
      expect(YouTubeClient.parseCompactViewCount('12M views'), 12000000);
      expect(YouTubeClient.parseCompactViewCount('4.5K views'), 4500);
      expect(YouTubeClient.parseCompactViewCount('1.2B'), 1200000000);
      expect(YouTubeClient.parseCompactViewCount('1,234,567 views'), 1234567);
      expect(YouTubeClient.parseCompactViewCount('850'), 850);
      expect(YouTubeClient.parseCompactViewCount(null), isNull);
      expect(YouTubeClient.parseCompactViewCount(''), isNull);
    });

    test('SearchResultRanker boosts tracks by log10 playCount and query click feedback', () async {
      final hitSong = Song(
        id: 'song_hit',
        title: 'Hukum',
        artist: 'Anirudh Ravichander',
        album: 'Jailer',
        duration: 207,
        coverUrl: 'https://example.com/hukum.jpg',
        source: 'saavn',
        streamUrl: 'https://example.com/hukum.m4a',
        playCount: 150000000,
      );
      final obscureCover = Song(
        id: 'song_cover',
        title: 'Hukum',
        artist: 'Anirudh Ravichander',
        album: 'Jailer',
        duration: 207,
        coverUrl: 'https://example.com/cover.jpg',
        source: 'saavn',
        streamUrl: 'https://example.com/cover.m4a',
        playCount: 12,
      );

      final popHit = SearchResultRanker.calculateSourcePopularity(hitSong);
      final popObscure = SearchResultRanker.calculateSourcePopularity(obscureCover);
      expect(popHit, greaterThan(popObscure));

      final intent = QueryNormalizer.understandQuery('hukum');
      const affinity = UserAffinityContext(
        favoriteIds: {},
        favoriteArtists: {},
        favoriteAlbums: {},
        historyArtistPlayCounts: {},
        historyAlbumPlayCounts: {},
        historySongIds: {},
      );

      final hitScoreBefore = SearchResultRanker.calculateCompositeRelevance(
        hitSong,
        intent,
        affinityContext: affinity,
      );
      final obscureScoreBefore = SearchResultRanker.calculateCompositeRelevance(
        obscureCover,
        intent,
        affinityContext: affinity,
      );
      expect(hitScoreBefore, greaterThan(obscureScoreBefore));

      await SearchClickFeedbackService.recordSelection('hukum', obscureCover);
      await SearchClickFeedbackService.recordSelection('hukum', obscureCover);
      await SearchClickFeedbackService.recordSelection('hukum', obscureCover);

      final obscureBoosted = SearchResultRanker.calculateCompositeRelevance(
        obscureCover,
        intent,
        affinityContext: affinity,
      );
      expect(obscureBoosted, greaterThan(obscureScoreBefore));
    });

    test('CatalogVocabularyService and RemoteProviderSearch emit typed offline entities', () async {
      CatalogVocabularyService.seedForTest(const [
        TypeaheadSuggestion(
          id: 'art_1',
          title: 'Anirudh Ravichander',
          subtitle: 'Composer',
          type: TypeaheadEntityType.artist,
        ),
        TypeaheadSuggestion(
          id: 'alb_1',
          title: 'Leo',
          subtitle: 'Anirudh Ravichander',
          type: TypeaheadEntityType.movie,
        ),
        TypeaheadSuggestion(
          id: 's_1',
          title: 'Leo Ordinary Person',
          subtitle: 'Anirudh Ravichander',
          type: TypeaheadEntityType.song,
        ),
      ]);

      final direct = CatalogVocabularyService.queryEntities('leo');
      expect(direct.length, 2);
      expect(direct.any((e) => e.type == TypeaheadEntityType.movie && e.title == 'Leo'), isTrue);

      final merged = await RemoteProviderSearch.getEntityTypeaheadSuggestions('anirudh', skipRemote: true);
      expect(merged, isNotEmpty);
      expect(merged.first.type, TypeaheadEntityType.artist);
      expect(merged.first.title, 'Anirudh Ravichander');
    });

    test('SearchResults carries autoCorrectedFrom and autoCorrectedTo metadata', () {
      final results = SearchResults(
        autoCorrectedFrom: 'anirudh hukm',
        autoCorrectedTo: 'anirudh hukum',
      );
      expect(results.autoCorrectedFrom, 'anirudh hukm');
      expect(results.autoCorrectedTo, 'anirudh hukum');
    });

    testWidgets('SearchCorrectionBanner renders Showing results for X and invokes exact override on tap',
        (tester) async {
      String? tappedExact;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SearchCorrectionBanner(
              autoCorrectedTo: 'anirudh hukum',
              autoCorrectedFrom: 'anirudh hukm',
              onDidYouMeanTap: (_) {},
              onSearchExactTap: (q) => tappedExact = q,
            ),
          ),
        ),
      );

      expect(find.textContaining('Showing results for anirudh hukum'), findsOneWidget);
      expect(find.textContaining('Search instead for anirudh hukm'), findsOneWidget);

      await tester.tap(find.byType(InkWell));
      await tester.pumpAndSettle();
      expect(tappedExact, 'anirudh hukm');
    });

    testWidgets('SearchActiveTypingSuggestions renders offline artist & movie entity rows', (tester) async {
      String? selectedQuery;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SearchActiveTypingSuggestions(
              query: 'anirudh',
              localSongMatches: const [],
              entitySuggestions: const [
                TypeaheadSuggestion(
                  id: 'art_anirudh',
                  title: 'Anirudh Ravichander',
                  subtitle: 'Music Director',
                  type: TypeaheadEntityType.artist,
                ),
                TypeaheadSuggestion(
                  id: 'mov_leo',
                  title: 'Leo',
                  subtitle: '2023 Soundtrack',
                  type: TypeaheadEntityType.movie,
                ),
              ],
              queryCompletions: const ['anirudh hits'],
              onPlaySong: (_) {},
              onSelectQuery: (q) => selectedQuery = q,
              onAppendQuery: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('ARTISTS, ALBUMS & SONGS'), findsOneWidget);
      expect(find.text('Anirudh Ravichander'), findsOneWidget);
      expect(find.text('Artist • Music Director'), findsOneWidget);
      expect(find.text('Leo'), findsOneWidget);
      expect(find.text('Movie • 2023 Soundtrack'), findsOneWidget);
      expect(selectedQuery, isNull);
    });

    test('findCorrection does not drop words from valid multi-word queries', () {
      CatalogVocabularyService.seedForTest(const [
        TypeaheadSuggestion(
          id: 'mov_vikram',
          title: 'Vikram',
          subtitle: '2022 Soundtrack',
          type: TypeaheadEntityType.movie,
        ),
        TypeaheadSuggestion(
          id: 'art_ani',
          title: 'Anirudh Ravichander',
          subtitle: 'Music Director',
          type: TypeaheadEntityType.artist,
        ),
      ]);

      final result = FuzzySearchService.findCorrection('vikram vedha');
      expect(result?.corrected.toLowerCase(), isNot('vikram'));
    });

    test('registerCandidates does not overwrite larger seeded vocabulary index', () {
      CatalogVocabularyService.seedForTest(const [
        TypeaheadSuggestion(
          id: 's1',
          title: 'Vikram',
          subtitle: 'Movie',
          type: TypeaheadEntityType.movie,
        ),
        TypeaheadSuggestion(
          id: 's2',
          title: 'Anirudh Ravichander',
          subtitle: 'Artist',
          type: TypeaheadEntityType.artist,
        ),
        TypeaheadSuggestion(
          id: 's3',
          title: 'Hukum',
          subtitle: 'Song',
          type: TypeaheadEntityType.song,
        ),
        TypeaheadSuggestion(
          id: 's4',
          title: 'Jailer',
          subtitle: 'Movie',
          type: TypeaheadEntityType.movie,
        ),
      ]);

      final beforeCount = FuzzyEngineRouter.indexedCount;
      expect(beforeCount, greaterThanOrEqualTo(4));

      FuzzySearchService.registerCandidates(const ['random term xyz']);
      expect(FuzzyEngineRouter.indexedCount, greaterThanOrEqualTo(beforeCount));
    });

    test('calculateSourcePopularity normalizes Saavn plays vs YouTube views', () {
      final saavn10M = Song(
        id: 'saavn_1',
        title: 'Hukum',
        artist: 'Anirudh',
        album: 'Jailer',
        coverUrl: 'https://example.com/saavn.jpg',
        duration: 210,
        streamUrl: 'https://example.com/saavn.m4a',
        source: 'saavn',
        playCount: 10000000,
      );
      final yt10M = Song(
        id: 'yt_1',
        title: 'Hukum',
        artist: 'Anirudh',
        album: 'Jailer',
        coverUrl: 'https://example.com/yt.jpg',
        duration: 210,
        streamUrl: 'https://youtube.com/watch?v=yt_1',
        source: 'youtube',
        playCount: 10000000,
      );

      final saavnPop = SearchResultRanker.calculateSourcePopularity(saavn10M);
      final ytPop = SearchResultRanker.calculateSourcePopularity(yt10M);
      expect(saavnPop, greaterThan(ytPop));
    });

    test('SearchClickFeedbackService applies 0.03 first-tap and 14-day half-life', () async {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final song = Song(
        id: 'song_decay_1',
        title: 'Hukum',
        artist: 'Anirudh',
        album: 'Jailer',
        coverUrl: 'https://example.com/decay.jpg',
        duration: 210,
        streamUrl: 'https://example.com/decay.m4a',
        source: 'saavn',
      );
      await SearchClickFeedbackService.recordSelection('hukum', song);

      final firstTap = SearchClickFeedbackService.getClickBoost(
        'hukum',
        'song_decay_1',
        nowEpochMs: nowMs,
      );
      expect(firstTap, closeTo(0.03, 0.005));

      await SearchClickFeedbackService.recordSelection('hukum', song);
      final secondTap = SearchClickFeedbackService.getClickBoost(
        'hukum',
        'song_decay_1',
        nowEpochMs: nowMs,
      );
      expect(secondTap, greaterThan(firstTap));

      final fourteenDaysLater =
          nowMs + const Duration(days: 14).inMilliseconds;
      final decayed = SearchClickFeedbackService.getClickBoost(
        'hukum',
        'song_decay_1',
        nowEpochMs: fourteenDaysLater,
      );
      expect(decayed, closeTo(secondTap * 0.5, 0.01));
    });

    test('CatalogVocabularyService.queryEntities uses prefix trie and preserves weight', () {
      CatalogVocabularyService.seedForTest(const [
        TypeaheadSuggestion(
          id: 'art_ani',
          title: 'Anirudh Ravichander',
          subtitle: 'Music Director',
          type: TypeaheadEntityType.artist,
          weight: 1.3,
        ),
        TypeaheadSuggestion(
          id: 'mov_leo',
          title: 'Leo',
          subtitle: '2023',
          type: TypeaheadEntityType.movie,
          weight: 1.1,
        ),
      ]);

      final matches = CatalogVocabularyService.queryEntities('anirudh');
      expect(matches, hasLength(1));
      expect(matches.first.id, 'art_ani');
      expect(matches.first.weight, 1.3);
    });

    test('Tamil word correction preserves pulli combining marks and does not rewrite paadal', () async {
      await FuzzyEngineRouter.init();
      FuzzyEngineRouter.rebuildIndex(const [
        'காதல் பாடல் தொகுப்பு',
        'Kaadhal Enbathu',
        'Anirudh Ravichander',
      ]);
      // Allow background Rust index sync to complete
      await FuzzyEngineRouter.flushPendingSyncForTest();

      if (FuzzyEngineRouter.isRustSearchReady) {
        final tamilHit = FuzzyEngineRouter.correctQueryWords('காதல் பாடல் தொகுபு');
        expect(tamilHit, isNotNull);
        expect(tamilHit!.id, 'காதல் பாடல் தொகுப்பு');

        final unknownHit = FuzzyEngineRouter.correctQueryWords('anirudh paadal');
        expect(unknownHit?.id.toLowerCase(), isNot('anirudh kaadhal'));
      } else {
        // Explicit Dart fallback verification so test never silently passes
        expect(FuzzyEngineRouter.activeEngineName, equals('dart'));
        expect(FuzzyEngineRouter.correctQueryWords('kaadhal enbatu'), isNull);
        final dartHits = FuzzyEngineRouter.search('kaadhal enbatu');
        expect(dartHits, isNotEmpty);
        expect(dartHits.first.id, equals('Kaadhal Enbathu'));
      }
    });
  });
}
