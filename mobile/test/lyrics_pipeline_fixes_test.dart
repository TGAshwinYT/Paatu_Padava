import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/network/lyrics_client.dart';
import 'package:paatu_padava_mobile/services/network/lyrics_fallback_providers.dart';
import 'package:paatu_padava_mobile/services/network/lyrics_sanitizer.dart';

void main() {
  group('Lyrics Pipeline Fixes Regression Tests', () {
    test('sanitizeTitle strips tags with trailing text after keywords', () {
      expect(
        LyricsClient.sanitizeTitle('Hukum (Official Video 4K)'),
        equals('Hukum'),
      );
      expect(
        LyricsClient.sanitizeTitle('Naa Ready (Lyric Video - Tamil)'),
        equals('Naa Ready'),
      );
      expect(
        LyricsClient.sanitizeTitle('Munbe Vaa (Official Audio Tamil)'),
        equals('Munbe Vaa'),
      );
    });

    test('generateTitleCandidates splits pipe-delimited titles and romanizes Tamil', () {
      final pipeCandidates = LyricsClient.generateTitleCandidates(
        'Full Video | Hukum | Jailer',
        artist: 'Anirudh Ravichander',
        album: 'Jailer',
      );
      expect(pipeCandidates, contains('Hukum'));
      expect(pipeCandidates.any((c) => c.toLowerCase() == 'full video'), isFalse);

      final tamilCandidates = LyricsClient.generateTitleCandidates('முன்பே வா');
      expect(tamilCandidates.length, greaterThanOrEqualTo(2));
      expect(
        tamilCandidates.any((c) => RegExp(r'[a-zA-Z]').hasMatch(c)),
        isTrue,
      );
    });

    test('sanitizeArtist returns empty string instead of putting record label back', () {
      expect(LyricsClient.sanitizeArtist('Sony Music South'), isEmpty);
      expect(LyricsClient.sanitizeArtist('Think Music India'), isEmpty);
      expect(
        LyricsClient.sanitizeArtist('Anirudh Ravichander, Sony Music South'),
        equals('Anirudh Ravichander'),
      );
    });

    test('LyricsFallbackProviders.buildLyricsOvhUri encodes slashes and question marks', () {
      final uri = LyricsFallbackProviders.buildLyricsOvhUri(
        title: 'Why? / What Now',
        artist: 'AC/DC',
      );
      expect(uri.pathSegments, equals(['v1', 'AC/DC', 'Why? / What Now']));
      expect(uri.toString(), contains('AC%2FDC'));
      expect(uri.toString(), contains('Why%3F'));
    });

    test('isCandidateTitleCompatible filters unrelated LRCLIB tracks', () {
      final candidates = ['Hukum', 'Jailer'];
      expect(
        LyricsSanitizer.isCandidateTitleCompatible(
          {'trackName': 'Hukum - Thalaivar Alappara'},
          candidates,
        ),
        isTrue,
      );
      expect(
        LyricsSanitizer.isCandidateTitleCompatible(
          {'trackName': 'Completely Unrelated Ballad'},
          candidates,
        ),
        isFalse,
      );
    });

    test('LyricsClient.parseLrc safely ignores empty or malformed LRC inputs', () {
      expect(LyricsClient.parseLrc(''), isEmpty);
      expect(LyricsClient.parseLrc('   \n  '), isEmpty);
      final lines = LyricsClient.parseLrc('[99:xx] broken\n[00:05.00] Valid line');
      expect(lines.any((l) => l.text == 'Valid line'), isTrue);
    });
  });
}
