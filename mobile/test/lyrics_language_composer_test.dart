import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/logic/language_detector.dart';
import 'package:paatu_padava_mobile/logic/queue/queue_tuner_controller.dart';
import 'package:paatu_padava_mobile/logic/queue/queue_tuner_mode.dart';
import 'package:paatu_padava_mobile/services/audio/radio_engine.dart';
import 'package:paatu_padava_mobile/ui/widgets/lyrics/sync_to_lyric_pill.dart';

void main() {
  group('SyncToLyricPill widget', () {
    testWidgets('hides when not scrolling and triggers onTap when visible',
        (tester) async {
      var tapped = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SyncToLyricPill(
              visible: false,
              onTap: () => tapped++,
            ),
          ),
        ),
      );
      expect(find.text('Sync to Lyric'), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SyncToLyricPill(
              visible: true,
              onTap: () => tapped++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sync to Lyric'), findsOneWidget);
      await tester.tap(find.text('Sync to Lyric'));
      expect(tapped, 1);
    });
  });

  group('Strict Same-Language Lock', () {
    test('Tamil lock rejects unknown Latin-script English and Hindi tracks', () {
      final englishUnknown = Song(
        id: 'en_1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        coverUrl: '',
        source: 'youtube',
      );
      final hindiExplicit = Song(
        id: 'hi_1',
        title: 'Kesariya',
        artist: 'Arijit Singh',
        coverUrl: '',
        language: 'hindi',
      );
      final tamilExplicit = Song(
        id: 'ta_1',
        title: 'Munbe Vaa',
        artist: 'A.R. Rahman',
        coverUrl: '',
        language: 'tamil',
      );
      final rahmanUnknown = Song(
        id: 'ta_2',
        title: 'Nenjukkule',
        artist: 'A.R. Rahman',
        coverUrl: '',
        source: 'youtube',
      );

      expect(LanguageDetector.isLanguageCompatible(englishUnknown, 'tamil'),
          isFalse);
      expect(LanguageDetector.isLanguageCompatible(hindiExplicit, 'tamil'),
          isFalse);
      expect(LanguageDetector.isLanguageCompatible(tamilExplicit, 'tamil'),
          isTrue);
      expect(LanguageDetector.isLanguageCompatible(rahmanUnknown, 'tamil'),
          isTrue);
    });

    test('English lock allows English tracks and rejects Tamil/Hindi tracks',
        () {
      final englishTrack = Song(
        id: 'en_2',
        title: 'Shape of You',
        artist: 'Ed Sheeran',
        coverUrl: '',
        source: 'youtube',
      );
      final tamilTrack = Song(
        id: 'ta_3',
        title: 'Why This Kolaveri Di',
        artist: 'Anirudh Ravichander',
        coverUrl: '',
        source: 'youtube',
      );

      expect(LanguageDetector.isLanguageCompatible(englishTrack, 'english'),
          isTrue);
      expect(LanguageDetector.isLanguageCompatible(tamilTrack, 'english'),
          isFalse);
    });
  });

  group('Composer metadata & canonical matching', () {
    test('matches canonical aliases without substring false positives', () {
      final rahmanA = Song(
        id: 'r1',
        title: 'Uyire',
        artist: 'Hariharan',
        composer: 'AR Rahman',
        coverUrl: '',
      );
      final rahmanB = Song(
        id: 'r2',
        title: 'Kun Faya Kun',
        artist: 'Mohit Chauhan',
        composer: 'A.R. Rahman',
        coverUrl: '',
      );
      final devaSong = Song(
        id: 'd1',
        title: 'Aagaya Suriyanai',
        artist: 'Deva',
        composer: 'Deva',
        coverUrl: '',
      );
      final devanSong = Song(
        id: 'd2',
        title: 'Some Song',
        artist: 'Devan Ekambaram',
        coverUrl: '',
      );

      expect(RadioEngine.isSharedMusicDirectorOrComposer(rahmanA, rahmanB),
          isTrue);
      expect(RadioEngine.isSharedMusicDirectorOrComposer(devaSong, devanSong),
          isFalse);
    });

    test('TrackEntity preserves composer across toMap, fromMap, and copyWith',
        () {
      final original = Song(
        id: 'c1',
        title: 'Hukum',
        artist: 'Anirudh Ravichander',
        composer: 'Anirudh Ravichander',
        coverUrl: '',
      );
      final roundTripped = Song.fromMap(original.toMap());
      expect(roundTripped.composer, 'Anirudh Ravichander');
      expect(roundTripped.copyWith(title: 'Hukum 2').composer,
          'Anirudh Ravichander');
    });

    test('QueueTunerController Composer mode respects sameLanguageLock',
        () async {
      final seed = Song(
        id: 'seed_ta',
        title: 'Munbe Vaa',
        artist: 'Shreya Ghoshal',
        composer: 'A.R. Rahman',
        language: 'tamil',
        coverUrl: '',
      );
      final tamilMatch = Song(
        id: 'm_ta',
        title: 'New York Nagaram',
        artist: 'A.R. Rahman',
        composer: 'A.R. Rahman',
        language: 'tamil',
        coverUrl: '',
      );
      final hindiMismatch = Song(
        id: 'm_hi',
        title: 'Tere Bina',
        artist: 'A.R. Rahman',
        composer: 'A.R. Rahman',
        language: 'hindi',
        coverUrl: '',
      );

      final ranked = await QueueTunerController.filterAndRankCandidates(
        seedSong: seed,
        candidates: [hindiMismatch, tamilMatch],
        mode: QueueTunerMode.composer,
        sameLanguageLock: true,
      );

      expect(ranked.map((s) => s.id), ['m_ta']);
    });
  });
}
