import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/core/dsa/indic_phonetic_key.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/search/query_normalizer.dart';
import 'package:paatu_padava_mobile/services/search/search_result_ranker.dart';
import 'package:paatu_padava_mobile/services/search/sound_key_scorer.dart';

Song _track(
  String id,
  String title, {
  String artist = 'Composer',
  int playCount = 100000,
  String source = 'saavn',
  String language = 'Tamil',
}) {
  return Song(
    id: id,
    title: title,
    artist: artist,
    album: 'OST',
    duration: 210,
    coverUrl: '',
    playCount: playCount,
    source: source,
    language: language,
  );
}

void main() {
  group('Strict Sound Key Negative Collision Guard (No Over-Merging)', () {
    const distinctPairs = <(String, String)>[
      ('kadal', 'kathal'),
      ('mari', 'maari'),
      ('vali', 'vaali'),
      ('pan', 'ban'),
      ('bala', 'pala'),
      ('tamil', 'damil'),
      ('kal', 'gal'),
      ('padam', 'badam'),
      ('kat', 'kut'),
      ('manam', 'maanam'),
    ];

    test('keeps all distinct word pairs separated in strict mode', () {
      for (final (a, b) in distinctPairs) {
        expect(
          IndicPhoneticKey.toStrictSoundKey(a),
          isNot(equals(IndicPhoneticKey.toStrictSoundKey(b))),
          reason: '$a and $b must NOT collide in strict ranking mode',
        );
      }
    });

    test('kadhal never ranks Kadal above exact Kadhal matches', () {
      final intent = QueryNormalizer.understandQuery('kadhal');
      final kadhalSong = _track('1', 'Kadhal Anukkal', playCount: 500000);
      final kadalSong = _track('2', 'Kadal Rasa Naan', playCount: 2000000);

      final s1 = SearchResultRanker.calculateCompositeRelevance(kadhalSong, intent);
      final s2 = SearchResultRanker.calculateCompositeRelevance(kadalSong, intent);
      expect(s1, greaterThan(s2));
    });

    test('short distinct pairs (mari/maari, vali/vaali, bala/pala, sema/sama) get 0 phonetic boost', () {
      for (final (q, other) in [
        ('mari', 'Maari'),
        ('vali', 'Vaali'),
        ('bala', 'Pala'),
        ('sema', 'Sama'),
        ('kadal', 'Kathal'),
        ('pan', 'Ban'),
        ('tamil', 'Damil'),
      ]) {
        expect(
          SoundKeyScorer.phoneticBoost(q, _track('t', other)),
          equals(0.0),
          reason: '$q must NOT receive phoneticBoost against $other',
        );
      }
    });
  });

  group('30+ Misspelled Query Precision & Popularity Benchmark', () {
    const benchmarkCases = <({String query, String expectedTitle})>[
      (query: 'punjiri', expectedTitle: 'Punchiri'),
      (query: 'punciri', expectedTitle: 'Punchiri'),
      (query: 'nenchame', expectedTitle: 'Nenjame'),
      (query: 'kaathal', expectedTitle: 'Kaadhal'),
      (query: 'mazhai', expectedTitle: 'Mazhai'),
      (query: 'poojai', expectedTitle: 'Poojai'),
      (query: 'thangam', expectedTitle: 'Dhangam'),
      (query: 'pachai', expectedTitle: 'Pajai'),
      (query: 'chennai', expectedTitle: 'Jennai'),
      (query: 'bhairava', expectedTitle: 'Phairava'),
      (query: 'aniruth', expectedTitle: 'Aniruth'),
      (query: 'ar rehman', expectedTitle: 'AR Rehman'),
      (query: 'chithra', expectedTitle: 'Jithra'),
      (query: 'chellama', expectedTitle: 'Jellama'),
      (query: 'konjam', expectedTitle: 'Koncham'),
      (query: 'manjal', expectedTitle: 'Manchal'),
      (query: 'anchaneyam', expectedTitle: 'Anjaneyam'),
      (query: 'sanchari', expectedTitle: 'Sanjari'),
      (query: 'punchai', expectedTitle: 'Punjai'),
      (query: 'chinthamani', expectedTitle: 'Jinthamani'),
      (query: 'thulli', expectedTitle: 'Dhulli'),
      (query: 'dhooram', expectedTitle: 'Thooram'),
      (query: 'bhoomi', expectedTitle: 'Phoomi'),
      (query: 'choodu', expectedTitle: 'Joodu'),
      (query: 'kunjumon', expectedTitle: 'Kunchumon'),
      (query: 'panchami', expectedTitle: 'Panjami'),
      (query: 'chanchala', expectedTitle: 'Janjala'),
      (query: 'vichitra', expectedTitle: 'Vijitra'),
      (query: 'ruchira', expectedTitle: 'Rujira'),
      (query: 'archana', expectedTitle: 'Arjana'),
    ];

    test('ranks expected phonetic match #1 across all 30 queries', () {
      int top1Hits = 0;
      for (final tc in benchmarkCases) {
        final intent = QueryNormalizer.understandQuery(tc.query);
        final target = _track('target', tc.expectedTitle, playCount: 1000000);
        final distractor = _track('dist', 'Completely Unrelated Song', playCount: 2000000);

        final targetScore = SearchResultRanker.calculateCompositeRelevance(target, intent);
        final distractorScore = SearchResultRanker.calculateCompositeRelevance(distractor, intent);
        if (targetScore > distractorScore) top1Hits++;
      }
      expect(top1Hits, equals(benchmarkCases.length));
    });

    test('popularity-weighted phonetic ranking puts official Punchiri above low-view typo', () {
      final intent = QueryNormalizer.understandQuery('punjiri');
      final official = _track('off', 'Punchiri', playCount: 5000000, source: 'saavn');
      final lowViewTypo = _track('low', 'Punjiri Cover', playCount: 300, source: 'youtube');

      final sOff = SearchResultRanker.calculateCompositeRelevance(official, intent);
      final sLow = SearchResultRanker.calculateCompositeRelevance(lowViewTypo, intent);
      expect(sOff, greaterThan(sLow));
    });

    test('near-miss collision ranks exact "Kadal" above "Kadhal" for query "kadal"', () {
      final intent = QueryNormalizer.understandQuery('kadal');
      final exact = _track('exact_kadal', 'Kadal', playCount: 500000);
      final nearMiss = _track('near_kadhal', 'Kadhal', playCount: 500000);

      final sExact = SearchResultRanker.calculateCompositeRelevance(exact, intent);
      final sNear = SearchResultRanker.calculateCompositeRelevance(nearMiss, intent);
      expect(sExact, greaterThan(sNear));
    });
  });
}
