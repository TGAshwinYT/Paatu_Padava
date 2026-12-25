import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/core/dsa/indic_phonetic_key.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/search/phonetic_variant_generator.dart';
import 'package:paatu_padava_mobile/services/search/search_cache.dart';
import 'package:paatu_padava_mobile/services/search/search_click_feedback_service.dart';
import 'package:paatu_padava_mobile/services/search/search_models.dart';
import 'package:paatu_padava_mobile/services/search/sound_key_scorer.dart';
import 'package:paatu_padava_mobile/services/storage/catalog_sound_index.dart';

Song _song(String id, String title, {String artist = 'Test Artist', String language = 'Malayalam'}) {
  return Song(
    id: id,
    title: title,
    artist: artist,
    album: 'Single',
    duration: 210,
    coverUrl: '',
    source: 'saavn',
    language: language,
  );
}

void main() {
  group('IndicPhoneticKey', () {
    test('maps punjiri, punchiri, punciri, and Malayalam script to the same sound key', () {
      final k1 = IndicPhoneticKey.toSoundKey('punjiri');
      final k2 = IndicPhoneticKey.toSoundKey('punchiri');
      final k3 = IndicPhoneticKey.toSoundKey('punciri');
      final k4 = IndicPhoneticKey.toSoundKey('പുഞ്ചിരി');

      expect(k1, equals(k2));
      expect(k2, equals(k3));
      expect(IndicPhoneticKey.isNearSoundMatch(k4, k1), isTrue);
    });

    test('maps common Tanglish spelling variants to identical keys without merging unrelated English', () {
      expect(IndicPhoneticKey.toSoundKey('kaadhal'), equals(IndicPhoneticKey.toSoundKey('kaathal')));
      expect(IndicPhoneticKey.toSoundKey('nenjame'), equals(IndicPhoneticKey.toSoundKey('nenchame')));
      expect(IndicPhoneticKey.toSoundKey('vaathi'), equals(IndicPhoneticKey.toSoundKey('vathi')));
      expect(IndicPhoneticKey.toSoundKey('cat'), isNot(equals(IndicPhoneticKey.toSoundKey('cut'))));
    });

    test('detects bounded edit-distance <= 1 on sound keys', () {
      final target = IndicPhoneticKey.toSoundKey('punchiri');
      final vowelSlip = IndicPhoneticKey.toSoundKey('punjuri');
      final transposed = IndicPhoneticKey.toSoundKey('punijri');

      expect(IndicPhoneticKey.isNearSoundMatch(target, vowelSlip), isTrue);
      expect(IndicPhoneticKey.isNearSoundMatch(target, transposed), isTrue);
    });
  });

  group('PhoneticVariantGenerator', () {
    test('generates punchiri from punjiri and skips short queries', () {
      expect(PhoneticVariantGenerator.generate('punjiri'), contains('punchiri'));
      expect(PhoneticVariantGenerator.generate('ab'), isEmpty);
    });
  });

  group('CatalogSoundIndex & SearchCache', () {
    setUp(() {
      CatalogSoundIndex.clear();
      SearchCache.clear();
      SearchClickFeedbackService.clearForTest();
    });

    test('CatalogSoundIndex finds Punchiri when queried with punjiri', () {
      CatalogSoundIndex.indexSongs([
        _song('s1', 'Punchiri Thanchum', artist: 'Vidyasagar'),
        _song('s2', 'Unrelated Song', artist: 'Other'),
      ]);

      final hits = CatalogSoundIndex.search('punjiri');
      expect(hits, isNotEmpty);
      expect(hits.first.id, equals('s1'));

      // Updating existing ID replaces old postings with new title.
      CatalogSoundIndex.indexSongs([_song('s1', 'Kaadhal Mazhai', artist: 'Vidyasagar')]);
      expect(CatalogSoundIndex.search('punjiri'), isEmpty);
      expect(CatalogSoundIndex.search('kaathal').first.title, equals('Kaadhal Mazhai'));
    });

    test('SearchCache does not alias different phonetic queries (J7)', () {
      final cached = SearchResults(songs: [_song('s1', 'Punchiri')]);
      SearchCache.put('punchiri', cached);

      expect(SearchCache.get('punjiri'), isNull);
      final hit = SearchCache.get('punchiri');
      expect(hit, isNotNull);
      expect(hit!.songs.first.title, equals('Punchiri'));
    });

    test('SearchClickFeedbackService learns canonical title rewrite', () async {
      await SearchClickFeedbackService.recordSelection('punjiri', _song('s1', 'Punchiri'));
      expect(SearchClickFeedbackService.getLearnedTitle('punjiri'), equals('Punchiri'));
    });

    test('SoundKeyScorer boosts phonetic title match and personal artist affinity', () {
      final boost = SoundKeyScorer.phoneticBoost('punjiri', _song('s1', 'Punchiri'));
      expect(boost, greaterThanOrEqualTo(0.28));

      final favSong = _song('s2', 'Love Song', artist: 'Anirudh Ravichander');
      final otherSong = _song('s3', 'Love Song', artist: 'Unknown Artist');
      final favBoost = SoundKeyScorer.personalAffinityBoost(
        favSong,
        favorites: [_song('f1', 'Hukum', artist: 'Anirudh Ravichander')],
      );
      final otherBoost = SoundKeyScorer.personalAffinityBoost(
        otherSong,
        favorites: [_song('f1', 'Hukum', artist: 'Anirudh Ravichander')],
      );
      expect(favBoost, greaterThan(otherBoost));
    });

    test('handles empty, whitespace, and punctuation-only queries safely', () {
      expect(CatalogSoundIndex.search(''), isEmpty);
      expect(CatalogSoundIndex.search('   '), isEmpty);
      expect(CatalogSoundIndex.search('!!!---...'), isEmpty);
      expect(SearchCache.get(''), isNull);
      expect(SoundKeyScorer.phoneticBoost('', _song('s1', 'Punchiri')), equals(0.0));
    });
  });
}
