import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/track_entity.dart';

void main() {
  group('J14-J18 TrackEntity matching & equality', () {
    test('J14: preserves Indic combining vowel marks in title keys', () {
      // Tamil: கல் (kal) vs கால் (kaal)
      final ta1 = TrackEntity(id: 'ta1', title: 'கல்', artist: 'A', album: '', coverUrl: '');
      final ta2 = TrackEntity(id: 'ta2', title: 'கால்', artist: 'A', album: '', coverUrl: '');
      expect(ta1.normalizedTitle, isNot(equals(ta2.normalizedTitle)));
      expect(ta1.cleanTitleKey, isNot(equals(ta2.cleanTitleKey)));

      // Hindi: कल vs काल
      final hi1 = TrackEntity(id: 'hi1', title: 'कल', artist: 'A', album: '', coverUrl: '');
      final hi2 = TrackEntity(id: 'hi2', title: 'काल', artist: 'A', album: '', coverUrl: '');
      expect(hi1.normalizedTitle, isNot(equals(hi2.normalizedTitle)));

      // Telugu: కల vs కాల
      final te1 = TrackEntity(id: 'te1', title: 'కల', artist: 'A', album: '', coverUrl: '');
      final te2 = TrackEntity(id: 'te2', title: 'కాల', artist: 'A', album: '', coverUrl: '');
      expect(te1.normalizedTitle, isNot(equals(te2.normalizedTitle)));

      // Malayalam: കൽ vs കാൽ
      final ml1 = TrackEntity(id: 'ml1', title: 'കൽ', artist: 'A', album: '', coverUrl: '');
      final ml2 = TrackEntity(id: 'ml2', title: 'കാൽ', artist: 'A', album: '', coverUrl: '');
      expect(ml1.normalizedTitle, isNot(equals(ml2.normalizedTitle)));
    });

    test('J15: same title with YouTube source does not match when artist and duration differ', () {
      final a = TrackEntity(id: '1', title: 'Rain', artist: 'Artist One', album: 'Alb A', coverUrl: '', duration: 180, source: 'saavn');
      final b = TrackEntity(id: '2', title: 'Rain', artist: 'Artist Two', album: 'Alb B', coverUrl: '', duration: 240, source: 'youtube');
      expect(a.isSameSongOrDub(b), isFalse);
    });

    test('J16: same artist and duration with dub keyword does not match unrelated titles', () {
      final a = TrackEntity(id: '1', title: 'Sunrise Tamil Version', artist: 'Composer X', album: 'Movie A', coverUrl: '', duration: 200);
      final b = TrackEntity(id: '2', title: 'Midnight', artist: 'Composer X', album: 'Movie B', coverUrl: '', duration: 200);
      expect(a.isSameSongOrDub(b), isFalse);
    });

    test('J18: equal TrackEntities always have identical hashCodes', () {
      final a = TrackEntity(id: 'same_id', title: 'Song A', artist: 'Artist 1', album: '', coverUrl: '');
      final b = TrackEntity(id: 'same_id', title: 'Song B', artist: 'Artist 2', album: '', coverUrl: '');
      expect(a == b, isTrue);
      expect(a.hashCode, equals(b.hashCode));
    });
  });
}
