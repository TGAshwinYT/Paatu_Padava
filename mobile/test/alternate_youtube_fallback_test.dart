import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/logic/stream_resolver.dart';

void main() {
  test('findAlternateYouTubeVideoId picks verified match and skips wrong/failed IDs',
      () async {
    final resolver = DefaultStreamResolver();
    final target = Song(
      id: 'badVideo123',
      title: 'Unsweetened Lemonade',
      artist: 'Amélie Farren',
      duration: 144,
      coverUrl: '',
      source: 'youtube',
    );

    final altId = await resolver.findAlternateYouTubeVideoId(
      target,
      failedVideoId: 'badVideo123',
      searchFn: (query, {int limit = 5}) async => [
        Song(
          id: 'badVideo123',
          title: 'Unsweetened Lemonade',
          artist: 'Amélie Farren',
          duration: 144,
          coverUrl: '',
          source: 'youtube',
        ),
        Song(
          id: 'remixVid123',
          title: 'Unsweetened Lemonade (Slowed + Reverb)',
          artist: 'Amélie Farren',
          duration: 170,
          coverUrl: '',
          source: 'youtube',
        ),
        Song(
          id: 'wrongDur123',
          title: 'Unsweetened Lemonade',
          artist: 'Amélie Farren',
          duration: 300,
          coverUrl: '',
          source: 'youtube',
        ),
        Song(
          id: 'goodAlt1234',
          title: 'Unsweetened Lemonade (Official Audio)',
          artist: 'Amélie Farren',
          duration: 145,
          coverUrl: '',
          source: 'youtube',
        ),
      ],
    );

    expect(altId, equals('goodAlt1234'));
  });
}
