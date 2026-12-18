import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/audio/queue_cooldown_manager.dart';
import 'package:paatu_padava_mobile/services/platform/artist_sanitizer.dart';
import 'package:paatu_padava_mobile/services/search/search_service.dart';
import 'package:paatu_padava_mobile/services/youtube_client.dart';
import 'package:paatu_padava_mobile/data/repositories/song_repository.dart';

Song createTestSong({
  required String id,
  required String title,
  required String artist,
  String album = 'Test Album',
  String coverUrl = 'https://c.saavncdn.com/test.jpg',
  int duration = 210,
  String source = 'saavn',
  String? language,
}) {
  return Song(
    id: id,
    title: title,
    artist: artist,
    album: album,
    coverUrl: coverUrl,
    duration: duration,
    source: source,
    language: language,
  );
}

void main() {
  group('Cross-Artist Same Song Deduplication & cleanTitleKey', () {
    test('Generates identical cleanTitleKey for same song with different artist or bracketed tags', () {
      final s1 = createTestSong(
        id: '1',
        title: 'Naa Ready (From "Leo")',
        artist: 'Anirudh Ravichander',
        album: 'Leo',
      );
      final s2 = createTestSong(
        id: '2',
        title: 'Naa Ready',
        artist: 'Thalapathy Vijay',
        album: 'Leo',
      );
      final s3 = createTestSong(
        id: '3',
        title: 'Naa Ready - Lyric Video',
        artist: 'Sony Music South',
        album: 'Leo',
      );
      final s4 = createTestSong(
        id: '4',
        title: 'Naa Ready [Leo]',
        artist: 'Anirudh & Vijay',
        album: 'Leo',
      );

      expect(s1.cleanTitleKey, equals('naa ready'));
      expect(s2.cleanTitleKey, equals('naa ready'));
      expect(s3.cleanTitleKey, equals('naa ready'));
      expect(s4.cleanTitleKey, equals('naa ready'));
    });

    test('deduplicateSongs removes duplicates even when artists differ', () {
      final s1 = createTestSong(
        id: 'saavn_1',
        title: 'Hukum - Thalaivar Alappara (From "Jailer")',
        artist: 'Anirudh Ravichander',
        album: 'Jailer',
        coverUrl: 'https://c.saavncdn.com/jailer.jpg',
        duration: 215,
        source: 'saavn',
      );
      final s2 = createTestSong(
        id: 'yt_1',
        title: 'Hukum - Thalaivar Alappara | Rajinikanth | Anirudh Ravichander',
        artist: 'Sun TV',
        album: 'Jailer',
        coverUrl: 'https://i.ytimg.com/vi/123/hqdefault.jpg',
        duration: 215,
        source: 'youtube',
      );

      final deduped = SongRepository.deduplicateSongs([s1, s2]);
      expect(deduped.length, equals(1));
      expect(deduped.first.id, equals('saavn_1'));
    });

    test('canonicalSongKey prevents different movies songs with generic titles from collapsing', () {
      final themeLeo = createTestSong(
        id: '1',
        title: 'Theme Song',
        artist: 'Anirudh',
        album: 'Leo',
        duration: 120,
      );
      final themeJailer = createTestSong(
        id: '2',
        title: 'Theme Song',
        artist: 'Anirudh',
        album: 'Jailer',
        duration: 180,
      );

      expect(themeLeo.canonicalSongKey, isNot(equals(themeJailer.canonicalSongKey)));
    });
  });

  group('Rolling 75-Song Cooldown Buffer (QueueCooldownManager)', () {
    setUp(() {
      QueueCooldownManager.clear();
    });
    tearDown(QueueCooldownManager.clear);

    test('Maintains up to 75 songs in cooldown and evicts oldest when capacity is exceeded', () {
      expect(QueueCooldownManager.activeCooldownCount, equals(0));

      final songs = List.generate(
        80,
        (i) => createTestSong(
          id: 'song_$i',
          title: 'Unique Track Title $i',
          artist: 'Artist $i',
        ),
      );

      // Add first 75 songs
      for (var i = 0; i < 75; i++) {
        QueueCooldownManager.recordPlayed(songs[i]);
      }

      expect(QueueCooldownManager.activeCooldownCount, equals(75));
      expect(QueueCooldownManager.isCoolingDown(songs[0]), isTrue);
      expect(QueueCooldownManager.isCoolingDown(songs[74]), isTrue);

      // Add 76th song (should evict song 0)
      QueueCooldownManager.recordPlayed(songs[75]);
      expect(QueueCooldownManager.activeCooldownCount, equals(75));
      expect(QueueCooldownManager.isCoolingDown(songs[0]), isFalse);
      expect(QueueCooldownManager.isCoolingDown(songs[75]), isTrue);

      // Add 77th song (should evict song 1)
      QueueCooldownManager.recordPlayed(songs[76]);
      expect(QueueCooldownManager.isCoolingDown(songs[1]), isFalse);
      expect(QueueCooldownManager.isCoolingDown(songs[76]), isTrue);
    });

    test('isCoolingDown recognizes same song even with different artist tag', () {
      final playedTrack = createTestSong(
        id: 'played_1',
        title: 'Chaleya (From "Jawan")',
        artist: 'Arijit Singh',
      );
      QueueCooldownManager.recordPlayed(playedTrack);

      final candidateTrack = createTestSong(
        id: 'candidate_1',
        title: 'Chaleya',
        artist: 'Anirudh Ravichander & Shilpa Rao',
      );

      expect(QueueCooldownManager.isCoolingDown(candidateTrack), isTrue);
    });

    test('clear() resets all cooldown history', () {
      final s = createTestSong(id: '1', title: 'Test', artist: 'Artist');
      QueueCooldownManager.recordPlayed(s);
      expect(QueueCooldownManager.isCoolingDown(s), isTrue);

      QueueCooldownManager.clear();
      expect(QueueCooldownManager.activeCooldownCount, equals(0));
      expect(QueueCooldownManager.isCoolingDown(s), isFalse);
    });
  });

  group('Single-Song Album Filtering (SearchService.filterGenuineAlbums)', () {
    test('Excludes single-song albums and items with "single" in title', () {
      final rawAlbums = [
        {
          'id': 'alb_1',
          'title': 'Leo (Original Motion Picture Soundtrack)',
          'song_count': '7',
          'year': '2023',
        },
        {
          'id': 'alb_2',
          'title': 'Bloody Sweet (From "Leo") - Single',
          'song_count': '1',
          'year': '2023',
        },
        {
          'id': 'alb_3',
          'title': 'Badass Single',
          'song_count': '2',
          'year': '2023',
        },
        {
          'id': 'alb_4',
          'title': 'Jailer',
          'song_count': '8',
          'year': '2023',
        },
      ];

      final filtered = SearchService.filterGenuineAlbums(rawAlbums);
      expect(filtered.length, equals(2));
      expect(filtered[0]['id'], equals('alb_1'));
      expect(filtered[0]['type'], equals('Album'));
      expect(filtered[1]['id'], equals('alb_4'));
      expect(filtered[1]['type'], equals('Album'));
    });
  });

  group('Artist Sanitizer (ArtistSanitizer)', () {
    test('Rejects record labels, VEVO channels, and media houses', () {
      expect(ArtistSanitizer.isGenuineArtist('Sony Music South'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('T-Series Tamil'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Saregama Tamil'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Think Music India'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Aditya Music'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Lahari Music'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Zee Music South'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('AnirudhVEVO'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Anirudh - Topic'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Sony Music India'), isFalse);
    });

    test('Rejects non-musician actors', () {
      expect(ArtistSanitizer.isGenuineArtist('Rajinikanth'), isFalse);
      expect(ArtistSanitizer.isGenuineArtist('Thalapathy Vijay'), isFalse);
    });

    test('Approves genuine musicians and singers', () {
      expect(ArtistSanitizer.isGenuineArtist('Anirudh Ravichander'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('A.R. Rahman'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('Yuvan Shankar Raja'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('Sid Sriram'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('Shreya Ghoshal'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('Ilaiyaraaja'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('S. P. Balasubrahmanyam'), isTrue);
      expect(ArtistSanitizer.isGenuineArtist('Harris Jayaraj'), isTrue);
    });

    test('Detects composite collaborations and multi-artist strings', () {
      expect(ArtistSanitizer.isCompositeOrMultiArtist('Arijit Singh & Chinmayi Sripada'), isTrue);
      expect(ArtistSanitizer.isCompositeOrMultiArtist('Anirudh feat. Jonita Gandhi'), isTrue);
      expect(ArtistSanitizer.isCompositeOrMultiArtist('Dhanush, Dhee'), isTrue);
      expect(ArtistSanitizer.isCompositeOrMultiArtist('Harris Jayaraj / Karthik'), isTrue);
      expect(ArtistSanitizer.isCompositeOrMultiArtist('Sid Sriram and Shreya Ghoshal'), isTrue);

      expect(ArtistSanitizer.isCompositeOrMultiArtist('Chinmayi'), isFalse);
      expect(ArtistSanitizer.isCompositeOrMultiArtist('A.R. Rahman'), isFalse);
      expect(ArtistSanitizer.isCompositeOrMultiArtist('Anthony Daasan'), isFalse);
      expect(ArtistSanitizer.isCompositeOrMultiArtist('Hiphop Tamizha'), isFalse);
    });

    test('Normalizes aliases to canonical artist names', () {
      expect(ArtistSanitizer.canonicalArtistName('Chinmayi Sripada'), equals('Chinmayi'));
      expect(ArtistSanitizer.canonicalArtistName('Chinmayi Sumit'), equals('Chinmayi'));
      expect(ArtistSanitizer.canonicalArtistName('Reetha Anthony Daasan'), equals('Anthony Daasan'));
      expect(ArtistSanitizer.canonicalArtistName('Gnana Anthony Daasan'), equals('Anthony Daasan'));
      expect(ArtistSanitizer.canonicalArtistName('AR Rahman'), equals('A.R. Rahman'));
      expect(ArtistSanitizer.canonicalArtistName('Anirudh'), equals('Anirudh Ravichander'));
      expect(ArtistSanitizer.canonicalArtistName('Yuvan'), equals('Yuvan Shankar Raja'));
      expect(ArtistSanitizer.canonicalArtistName('G.V. Prakash'), equals('G.V. Prakash Kumar'));
    });

    test('Identifies duplicate and variant artist names correctly', () {
      expect(ArtistSanitizer.areSameOrVariantArtists('Chinmayi', 'Chinmayi Sripada'), isTrue);
      expect(ArtistSanitizer.areSameOrVariantArtists('Chinmayi', 'Chinmayi Sumit'), isTrue);
      expect(ArtistSanitizer.areSameOrVariantArtists('Anthony Daasan', 'Reetha Anthony Daasan'), isTrue);
      expect(ArtistSanitizer.areSameOrVariantArtists('Anthony Daasan', 'Gnana Anthony Daasan'), isTrue);
      expect(ArtistSanitizer.areSameOrVariantArtists('A.R. Rahman', 'AR Rahman'), isTrue);

      // Completely distinct artists should not match
      expect(ArtistSanitizer.areSameOrVariantArtists('Harris Jayaraj', 'Haricharan'), isFalse);
      expect(ArtistSanitizer.areSameOrVariantArtists('Pradeep Kumar', 'G.V. Prakash Kumar'), isFalse);
      expect(ArtistSanitizer.areSameOrVariantArtists('Shreya Ghoshal', 'Chinmayi'), isFalse);
    });

    test('extractArtistFromVideo extracts genuine musician from YouTube video title', () {
      final parsed1 = ArtistSanitizer.extractArtistFromVideo(
        'Naa Ready - Lyric Video | Leo | Thalapathy Vijay | Anirudh Ravichander',
        'Sony Music South',
      );
      expect(parsed1, equals('Anirudh Ravichander'));

      final parsed2 = ArtistSanitizer.extractArtistFromVideo(
        'Hukum - Thalaivar Alappara | Jailer | Rajinikanth | Anirudh Ravichander',
        'Sun TV',
      );
      expect(parsed2, equals('Anirudh Ravichander'));

      final parsed3 = ArtistSanitizer.extractArtistFromVideo(
        '@SaiAbhyankkar - Pavazha Malli (Official Music Video)',
        'Think Indie',
      );
      expect(parsed3, equals('Sai Abhyankkar'));
    });

    test('extractAllGenuineArtists extracts all distinct genuine artists from collaborations', () {
      final multi1 = ArtistSanitizer.extractAllGenuineArtists('Anirudh Ravichander, Sai Abhyankkar');
      expect(multi1, containsAll(['Anirudh Ravichander', 'Sai Abhyankkar']));
      expect(multi1.length, equals(2));

      final multi2 = ArtistSanitizer.extractAllGenuineArtists('A.R. Rahman & Sid Sriram feat. Shreya Ghoshal');
      expect(multi2, containsAll(['A.R. Rahman', 'Sid Sriram', 'Shreya Ghoshal']));

      final withActor = ArtistSanitizer.extractAllGenuineArtists('Anirudh Ravichander, Thalapathy Vijay');
      expect(withActor, equals(['Anirudh Ravichander'])); // Actor filtered out

      final single = ArtistSanitizer.extractAllGenuineArtists('Yuvan Shankar Raja');
      expect(single, equals(['Yuvan Shankar Raja']));
    });

    test('YouTube handle extraction and clean title matching', () {
      final ytTitleCleaned = YouTubeClient.cleanTitle('@SaiAbhyankkar - Pavazha Malli (Official Music Video) | Think Indie');
      expect(ytTitleCleaned, equals('Pavazha Malli'));

      final ytSong = createTestSong(
        id: 'yt_1',
        title: '@SaiAbhyankkar - Pavazha Malli',
        artist: 'Think Indie',
        source: 'youtube',
        duration: 250,
      );
      final saavnSong = createTestSong(
        id: 'saavn_1',
        title: 'Pavazha Malli (From "Think Indie")',
        artist: 'Sai Abhyankkar',
        source: 'saavn',
        duration: 248,
      );

      expect(ytSong.cleanTitleKey, equals('pavazha malli'));
      expect(saavnSong.cleanTitleKey, equals('pavazha malli'));

      final deduplicated = SongRepository.deduplicateSongs([ytSong, saavnSong]);
      expect(deduplicated.length, equals(1));
    });
  });

  group('Album Cover Integrity (SongRepository.ensureDistinctCovers)', () {
    test('Preserves authentic album art and never replaces covers of songs from same album', () {
      const leoCover = 'https://c.saavncdn.com/leo_soundtrack_500x500.jpg';
      final songs = [
        createTestSong(id: '1', title: 'Bloody Sweet', artist: 'Anirudh', album: 'Leo', coverUrl: leoCover),
        createTestSong(id: '2', title: 'Naa Ready', artist: 'Anirudh & Vijay', album: 'Leo', coverUrl: leoCover),
        createTestSong(id: '3', title: 'Badass', artist: 'Anirudh', album: 'Leo', coverUrl: leoCover),
        createTestSong(id: '4', title: 'Ordinary Person', artist: 'Anirudh', album: 'Leo', coverUrl: leoCover),
      ];

      final distinct = SongRepository.ensureDistinctCovers(songs);
      expect(distinct.length, equals(4));
      for (final s in distinct) {
        expect(s.coverUrl, equals(leoCover));
      }
    });

    test('Upgrades insecure HTTP cover URLs to HTTPS', () {
      final songs = [
        createTestSong(id: '1', title: 'Song 1', artist: 'Artist', coverUrl: 'http://c.saavncdn.com/test.jpg'),
      ];

      final distinct = SongRepository.ensureDistinctCovers(songs);
      expect(distinct.first.coverUrl, startsWith('https://'));
    });
  });

  group('Phonetic Query Expansion (SearchService.expandPhoneticQuery)', () {
    test('Expands common South Indian phonetic spellings and Tanglish phrases', () {
      expect(SearchService.expandPhoneticQuery('aniruth'), equals('anirudh'));
      expect(SearchService.expandPhoneticQuery('ar rehman'), equals('ar rahman'));
      expect(SearchService.expandPhoneticQuery('vathi coming'), equals('Vaathi Coming'));
      expect(SearchService.expandPhoneticQuery('rowdy bby'), equals('Rowdy Baby'));
      expect(SearchService.expandPhoneticQuery('arabik kuthu'), equals('Arabic Kuthu'));
      expect(SearchService.expandPhoneticQuery('pudhumazha'), equals('Puthu Mazha'));
    });
  });

  group('Search Cache LRU In-Memory Store (SearchCache)', () {
    setUp(() {
      SearchCache.clear();
    });
    tearDown(SearchCache.clear);

    test('Caches and retrieves unified search results instantly', () {
      final testResult = SearchResults(
        topResult: {'title': 'Anirudh Ravichander', 'type': 'Artist'},
        songs: [createTestSong(id: '1', title: 'Hukum', artist: 'Anirudh')],
      );

      expect(SearchCache.get('anirudh_tamil'), isNull);
      SearchCache.put('anirudh_tamil', testResult);

      final cached = SearchCache.get('anirudh_tamil');
      expect(cached, isNotNull);
      expect(cached!.songs.first.title, equals('Hukum'));
    });

    test('Evicts oldest entries when capacity exceeds maxEntries (60)', () {
      for (var i = 0; i < 65; i++) {
        SearchCache.put(
          'query_$i',
          SearchResults(
            songs: [createTestSong(id: '$i', title: 'Title $i', artist: 'Artist')],
          ),
        );
      }

      // First 5 should have been evicted
      expect(SearchCache.get('query_0'), isNull);
      expect(SearchCache.get('query_4'), isNull);
      // Items 5-64 should be present
      expect(SearchCache.get('query_5'), isNotNull);
      expect(SearchCache.get('query_64'), isNotNull);
    });
  });

  group('Cross-Language Barrier & Contamination Prevention', () {
    test('isLanguageMismatch correctly flags Hindi songs when target is Tamil', () {
      final hindiSong1 = createTestSong(
        id: 'h1',
        title: 'Tum Hi Ho',
        artist: 'Arijit Singh',
        album: 'Aashiqui 2',
        language: 'hindi',
      );
      final hindiSong2 = createTestSong(
        id: 'h2',
        title: 'केसरिया (Kesariya)',
        artist: 'Arijit Singh',
        album: 'Brahmastra',
      );
      final hindiSong3 = createTestSong(
        id: 'h3',
        title: 'Chaleya - Bollywood Hits',
        artist: 'Arijit Singh',
        album: 'Jawan',
      );
      final tamilSong = createTestSong(
        id: 't1',
        title: 'Naa Ready',
        artist: 'Anirudh Ravichander',
        album: 'Leo',
        language: 'tamil',
      );

      expect(SongRepository.isLanguageMismatch(hindiSong1, 'Tamil'), isTrue);
      expect(SongRepository.isLanguageMismatch(hindiSong2, 'Tamil'), isTrue);
      expect(SongRepository.isLanguageMismatch(hindiSong3, 'Tamil'), isTrue);
      expect(SongRepository.isLanguageMismatch(tamilSong, 'Tamil'), isFalse);
    });

    test('filterByLanguage purges Hindi songs from Tamil search or trending results', () {
      final songs = [
        createTestSong(id: '1', title: 'Hukum', artist: 'Anirudh', language: 'tamil'),
        createTestSong(id: '2', title: 'Apna Bana Le', artist: 'Arijit Singh', language: 'hindi'),
        createTestSong(id: '3', title: 'Arabic Kuthu', artist: 'Anirudh', language: 'tamil'),
        createTestSong(id: '4', title: 'Jhoome Jo Pathaan - Hindi Hit', artist: 'Vishal-Shekhar'),
      ];

      final filtered = SongRepository.filterByLanguage(songs, 'Tamil');
      expect(filtered.length, equals(2));
      expect(filtered.map((s) => s.id), containsAll(['1', '3']));
      expect(filtered.map((s) => s.id), isNot(contains('2')));
      expect(filtered.map((s) => s.id), isNot(contains('4')));
    });

    test('SearchService.scoreSong gives 0.0 to cross-language mismatches when explicit language is set', () {
      final intent = SearchService.understandQuery('Top Tamil Hits');
      expect(intent.explicitLanguage, equals('Tamil'));

      final hindiSong = createTestSong(
        id: 'h1',
        title: 'Top Hits - Hindi Bollywood Nonstop',
        artist: 'Various Artists',
        language: 'hindi',
      );
      final tamilSong = createTestSong(
        id: 't1',
        title: 'Top Hits - Tamil Chartbusters',
        artist: 'Anirudh Ravichander',
        language: 'tamil',
      );

      final hindiScore = SearchService.scoreSong(hindiSong, intent, preferredLanguages: ['Tamil']);
      final tamilScore = SearchService.scoreSong(tamilSong, intent, preferredLanguages: ['Tamil']);

      expect(hindiScore, equals(0.0));
      expect(tamilScore, greaterThan(0.5));
    });
  });
}
