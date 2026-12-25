import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/search/search_click_feedback_service.dart';
import 'package:paatu_padava_mobile/services/search/search_filter_engine.dart';
import 'package:paatu_padava_mobile/services/search/search_models.dart';
import 'package:paatu_padava_mobile/services/search/search_result_ranker.dart';
import 'package:paatu_padava_mobile/services/search/sound_key_scorer.dart';

Song _song(String id, String title, String artist, {int duration = 0, String source = 'saavn'}) =>
    Song(id: id, title: title, artist: artist, album: '', duration: duration, coverUrl: '', source: source);

void main() {
  group('Part 6 Search & Feedback Regression Tests (M5-M9, M13)', () {
    test('M5: filterPlaylistsByRelevanceAndLanguage retains explicit bengali query matches', () {
      final playlists = [
        {'title': 'Bengali Hits', 'language': 'bengali', 'source': 'saavn'},
        {'title': 'Gujarati Beats', 'language': 'gujarati', 'source': 'saavn'},
      ];
      final res = SearchFilterEngine.filterPlaylistsByRelevanceAndLanguage(
        playlists,
        query: 'bengali hits',
        language: 'tamil',
      );
      expect(res.length, equals(1));
      expect(res.first['title'], equals('Bengali Hits'));
    });

    test('M6: deduplicateAndRankUnified keeps same-title JioSaavn songs from different artists', () {
      final s1 = _song('1', 'Kanmani', 'Ilaiyaraaja', duration: 0);
      final s2 = _song('2', 'Kanmani', 'A.R. Rahman', duration: 0);
      const intent = QueryIntent(
        rawQuery: 'Kanmani',
        cleanQuery: 'Kanmani',
        coreSubject: 'Kanmani',
        transliteratedQuery: 'Kanmani',
      );
      final ranked = SearchResultRanker.deduplicateAndRankUnified(
        saavnSongs: [s1, s2],
        ytSongs: const [],
        intent: intent,
        history: const [],
        favorites: const [],
      );
      expect(ranked.map((s) => s.id).toSet(), containsAll(['1', '2']));
    });

    test('M7: filterGenuineAlbums rejects 2-char title false containment', () {
      final albums = [
        {'title': 'Hi', 'artist': 'Other', 'song_count': 5},
        {'title': 'Anirudh Hits', 'artist': 'Anirudh', 'song_count': 10},
      ];
      final filtered = SearchFilterEngine.filterGenuineAlbums(albums, query: 'anirudh hits');
      expect(filtered.map((a) => a['title']).toList(), equals(['Anirudh Hits']));
    });

    test('M8: SoundKeyScorer.titleMatchesOrPhonetic rejects empty query and short title containment', () {
      expect(SoundKeyScorer.titleMatchesOrPhonetic('Any Track', ''), isFalse);
      expect(SoundKeyScorer.titleMatchesOrPhonetic('Ma', 'manam'), isFalse);
      expect(SoundKeyScorer.titleMatchesOrPhonetic('Manam', 'manam'), isTrue);
    });

    test('M9: SoundKeyScorer.personalAffinityBoost avoids substring artist collisions', () {
      final fav = _song('f1', 'Fav Track', 'Aram');
      final cand = _song('c1', 'Other Track', 'Ram');
      final boost = SoundKeyScorer.personalAffinityBoost(cand, favorites: [fav], history: const []);
      expect(boost, equals(0.0));
    });

    test('M13: SearchClickFeedbackService uses true LRU eviction', () async {
      SearchClickFeedbackService.clearForTest();
      await SearchClickFeedbackService.recordSelection('query_0', _song('s0', 'Song 0', 'Artist'));
      for (int i = 1; i < SearchClickFeedbackService.maxQueries; i++) {
        await SearchClickFeedbackService.recordSelection('query_$i', _song('s$i', 'Song $i', 'Artist'));
      }
      // Touch query_0 so query_1 becomes the least-recently-used entry
      expect(SearchClickFeedbackService.getClickBoost('query_0', 's0'), greaterThan(0.0));
      await SearchClickFeedbackService.recordSelection('query_new', _song('sn', 'Song N', 'Artist'));
      expect(SearchClickFeedbackService.getClickBoost('query_0', 's0'), greaterThan(0.0));
      expect(SearchClickFeedbackService.getClickBoost('query_1', 's1'), equals(0.0));
      SearchClickFeedbackService.clearForTest();
    });
  });
}
