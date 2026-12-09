import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/platform/artist_sanitizer.dart';
import 'package:paatu_padava_mobile/services/search/search_filter_engine.dart';

void main() {
  group('ArtistSanitizer channel and placeholder filtering', () {
    test('rejects YouTube channel names and language-tagged uploaders', () {
      expect(ArtistSanitizer.isGenuineArtist('Timmy (Tamil)'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('XYZ Beats'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Tamil Vlogs'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Sony Music South'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('T-Series Tamil'), isFalse);

      expect(ArtistSanitizer.isGenuineArtist('A.R. Rahman'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('Anirudh Ravichander'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('Hiphop Tamizha'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('Daft Punk'), isTrue);
    });

    test('detects generic mic/camera placeholders and album covers as non-portraits', () {
      expect(ArtistSanitizer.isPlaceholderImage('https://static.saavncdn.com/_i/3.0/artist-default.png'), isTrue);
      expect(ArtistSanitizer.isPlaceholderImage('https://c.saavncdn.com/default_artist_500x500.jpg'), isTrue);
      expect(ArtistSanitizer.isPlaceholderImage('https://static.saavncdn.com/images/camera_icon.svg'), isTrue);
      expect(ArtistSanitizer.isRealArtistPortrait('https://c.saavncdn.com/123/albums/varisu_500x500.jpg'), isFalse);
      expect(ArtistSanitizer.isRealArtistPortrait('https://c.saavncdn.com/artists/Anirudh_500x500.jpg'), isTrue);
    });

    test('isVerifiedOrGenuineArtistEntry rejects unverified placeholder profiles', () {
      final unverified = [
        {'name': 'Tamil Mani', 'image': 'https://static.saavncdn.com/_i/3.0/artist-default.png'},
        {'name': 'Tamilkavin', 'image': ''},
        {'name': 'Timmy (Tamil)', 'image': 'https://c.saavncdn.com/artists/timmy_500x500.jpg'},
      ];

      for (final entry in unverified) {
        expect(
          ArtistSanitizer.isVerifiedOrGenuineArtistEntry(entry),
          isFalse,
          reason: '${entry['name']} should be rejected',
        );
      }

      expect(
        ArtistSanitizer.isVerifiedOrGenuineArtistEntry({
          'name': 'A.R. Rahman',
          'image': 'https://c.saavncdn.com/artists/AR_Rahman_500x500.jpg',
        }),
        isTrue,
      );
    });
  });

  group('SearchFilterEngine.filterArtistsByLanguage', () {
    test('purges unverified placeholder profiles and channel names from Search', () {
      final raw = [
        {'id': '1', 'name': 'Tamil Mani', 'image': 'https://static.saavncdn.com/_i/3.0/artist-default.png', 'language': 'tamil'},
        {'id': '2', 'name': 'Tamilkavin', 'image': '', 'language': 'tamil'},
        {'id': '3', 'name': 'Timmy (Tamil)', 'image': 'https://c.saavncdn.com/artists/timmy.jpg', 'language': 'tamil'},
        {'id': '4', 'name': 'Anirudh Ravichander', 'image': 'https://c.saavncdn.com/artists/anirudh_500x500.jpg', 'language': 'tamil'},
        {'id': '5', 'name': 'Sai Abhyankkar', 'image': 'https://c.saavncdn.com/artists/sai_500x500.jpg', 'language': 'tamil'},
      ];

      final filtered = SearchFilterEngine.filterArtistsByLanguage(
        raw,
        language: 'Tamil',
        query: 'Tamil',
      );

      expect(filtered.map((e) => e['name']).toList(), [
        'Anirudh Ravichander',
        'Sai Abhyankkar',
      ]);
    });
  });
}
