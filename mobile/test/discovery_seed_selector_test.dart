import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/logic/home/discovery_seed_selector.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/ui/theme/app_theme.dart';
import 'package:paatu_padava_mobile/ui/widgets/home/portrait_discovery_shelf.dart';
import 'helpers/layout_harness.dart';

Song _song(
  String id,
  String title, {
  String artist = 'Artist',
  String album = 'Album',
  String cover = '',
  String language = 'Tamil',
}) {
  return Song(
    id: id,
    title: title,
    artist: artist,
    album: album,
    coverUrl: cover,
    duration: 210,
    language: language,
  );
}

void main() {
  group('DiscoverySeedSelector', () {
    test('collapses multiple tracks from the same film into a single card', () {
      final jailerSongs = [
        _song('j1', 'Putaapu Gang', artist: 'Anirudh Ravichander', album: 'Jailer 2', cover: 'https://img/j1'),
        _song('j2', 'Ala Bolelo (From "Jailer 2")', artist: 'Anirudh Ravichander', album: 'Jailer 2', cover: 'https://img/j2'),
        _song('j3', 'One Sun One Moon (From "Jailer 2")', artist: 'Anirudh Ravichander', album: 'Jailer 2', cover: 'https://img/j3'),
        _song('j4', 'One Name (From "Jailer 2")', artist: 'Anirudh Ravichander', album: 'Jailer 2', cover: 'https://img/j4'),
        _song('j5', 'Bindaas', artist: 'Anirudh Ravichander', album: 'Jailer 2', cover: 'https://img/j5'),
        _song('k1', 'Kadhale Kadhale', artist: 'Hiphop Tamizha', album: 'Indru Netru Naalai', cover: 'https://img/k1'),
        _song('m1', 'Rowdy Baby', artist: 'Dhanush', album: 'Maari 2', cover: 'https://img/m1'),
      ];

      final seeds = DiscoverySeedSelector.selectSeeds(madeForYou: jailerSongs, limit: 6);
      final jailerCount = seeds.where((s) => DiscoverySeedSelector.normalizeFilmKey(s.song) == 'jailer 2').length;

      expect(jailerCount, 1);
      expect(seeds.length, 3); // 3 distinct films: Jailer 2, Indru Netru Naalai, Maari 2
    });

    test('prioritizes Favorites, Recent History, Onboarding Favorite Artists, and Fresh Discovery', () {
      final fav = _song('f1', 'Munbe Vaa', artist: 'A.R. Rahman', album: 'Sillunu Oru Kaadhal');
      final hist = _song('h1', 'Kanmani Anbodu', artist: 'Ilaiyaraaja', album: 'Guna');
      final artistMatch = _song('a1', 'Vaa Vaathi', artist: 'G.V. Prakash Kumar', album: 'Vaathi');
      final other = _song('d1', 'Katchi Sera', artist: 'Sai Abhyankkar', album: 'Think Indie');

      final seeds = DiscoverySeedSelector.selectSeeds(
        favorites: [fav],
        recentHistory: [hist],
        madeForYou: [artistMatch, other],
        favoriteArtists: ['G.V. Prakash Kumar'],
        limit: 6,
      );

      expect(seeds.map((s) => s.reasonLabel).toList(), [
        'Because you liked',
        'Recently played',
        'Your artist',
        'Discover',
      ]);
    });

    test('strips (From "...") from card headline and formats Artist • Album subtitle', () {
      final song = _song(
        'j3',
        'One Sun One Moon (From "Jailer 2")',
        artist: 'Anirudh Ravichander',
        album: 'Jailer 2',
      );
      final seeds = DiscoverySeedSelector.selectSeeds(madeForYou: [song], limit: 4);

      expect(seeds.single.cleanTitle, 'One Sun One Moon');
      expect(seeds.single.subtitle, 'Anirudh Ravichander • Jailer 2');
    });

    test('interleaves preferred languages round-robin for multi-language parity', () {
      final pool = [
        _song('t1', 'Tamil 1', artist: 'Artist T1', album: 'Film T1', language: 'Tamil'),
        _song('t2', 'Tamil 2', artist: 'Artist T2', album: 'Film T2', language: 'Tamil'),
        _song('h1', 'Hindi 1', artist: 'Artist H1', album: 'Film H1', language: 'Hindi'),
        _song('h2', 'Hindi 2', artist: 'Artist H2', album: 'Film H2', language: 'Hindi'),
      ];

      final seeds = DiscoverySeedSelector.selectSeeds(
        madeForYou: pool,
        preferredLanguages: ['Tamil', 'Hindi'],
        limit: 4,
      );

      expect(seeds.map((s) => s.song.language).toList(), ['Tamil', 'Hindi', 'Tamil', 'Hindi']);
    });

    test('keeps artist names like Daft Punk intact while splitting ft./feat. tokens', () {
      final daft = _song('dp1', 'Get Lucky', artist: 'Daft Punk', album: 'Random Access Memories');
      final collab = _song('c1', 'Collab Song', artist: 'Anirudh ft. Jonita', album: 'Doctor');

      final seeds = DiscoverySeedSelector.selectSeeds(madeForYou: [daft, collab], limit: 4);
      expect(seeds[0].subtitle, 'Daft Punk • Random Access Memories');
      expect(seeds[1].subtitle, 'Anirudh • Doctor');
    });

    test('preserves multi-language balance across favorites, history, and discovery stages', () {
      final favs = [
        _song('tf1', 'Tamil Fav 1', artist: 'TFA1', album: 'TFA Film 1', language: 'Tamil'),
        _song('tf2', 'Tamil Fav 2', artist: 'TFA2', album: 'TFA Film 2', language: 'Tamil'),
      ];
      final hist = [
        _song('th1', 'Tamil Hist 1', artist: 'THA1', album: 'THA Film 1', language: 'Tamil'),
        _song('th2', 'Tamil Hist 2', artist: 'THA2', album: 'THA Film 2', language: 'Tamil'),
      ];
      final disc = [
        _song('td1', 'Tamil Disc 1', artist: 'TDA1', album: 'TDA Film 1', language: 'Tamil'),
        _song('td2', 'Tamil Disc 2', artist: 'TDA2', album: 'TDA Film 2', language: 'Tamil'),
        _song('hd1', 'Hindi Disc 1', artist: 'HDA1', album: 'HDA Film 1', language: 'Hindi'),
        _song('hd2', 'Hindi Disc 2', artist: 'HDA2', album: 'HDA Film 2', language: 'Hindi'),
        _song('hd3', 'Hindi Disc 3', artist: 'HDA3', album: 'HDA Film 3', language: 'Hindi'),
        _song('hd4', 'Hindi Disc 4', artist: 'HDA4', album: 'HDA Film 4', language: 'Hindi'),
      ];

      final seeds = DiscoverySeedSelector.selectSeeds(
        favorites: favs,
        recentHistory: hist,
        madeForYou: disc,
        preferredLanguages: ['Tamil', 'Hindi'],
        limit: 8,
      );

      final tamilCount = seeds.where((s) => s.song.language == 'Tamil').length;
      final hindiCount = seeds.where((s) => s.song.language == 'Hindi').length;
      expect(tamilCount, 4);
      expect(hindiCount, 4);
    });
  });

  group('PortraitDiscoveryShelf layout matrix', () {
    for (final device in kDevices) {
      for (final scale in kTextScales) {
        testWidgets('$device @ text x$scale has no layout errors', (tester) async {
          final widget = Scaffold(
            body: SingleChildScrollView(
              child: PortraitDiscoveryShelf(
                title: 'Find your next favourite song',
                seedSongs: [
                  _song('s1', 'One Sun One Moon (From "Jailer 2")', artist: 'Anirudh Ravichander', album: 'Jailer 2'),
                  _song('s2', 'காதல் பாடல் தொகுப்பு', artist: 'A.R. Rahman', album: 'Alaipayuthey'),
                  _song('s3', 'Very Long Song Title That Should Ellipsize Cleanly Without Overflowing', artist: 'Yuvan Shankar Raja', album: 'Paiyaa'),
                ],
              ),
            ),
          );

          final report = await pumpAndCollectLayoutErrors(
            tester,
            widget,
            device: device,
            textScale: scale,
            theme: AppTheme.darkTheme,
          );
          expect(report.layoutErrors, isEmpty, reason: report.layoutErrors.join('\n'));
        });
      }
    }
  });
}
