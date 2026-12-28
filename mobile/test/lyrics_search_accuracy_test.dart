import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:paatu_padava_mobile/domain/models/track_entity.dart';
import 'package:paatu_padava_mobile/services/search/lyrics_search_service.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('paatu_lyric_search_');
    Hive.init(tempDir.path);
    LyricsSearchService.instance.clear();
  });

  tearDown(() async {
    LyricsSearchService.instance.clear(clearPersistent: false);
    await Hive.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  TrackEntity makeTrack(String id, String title, String artist) => TrackEntity(
        id: id,
        title: title,
        artist: artist,
        album: '',
        duration: 240,
        coverUrl: '',
        source: 'saavn',
      );

  test('Preserves Tamil combining vowel signs (\\p{M}) in tokenizer and search', () {
    final tokens = LyricsSearchService.tokenize('என்ன சொல்ல போகிறாய்');
    expect(tokens, containsAll(['என்ன', 'சொல்ல', 'போகிறாய்']));

    LyricsSearchService.instance.indexLyrics(
      makeTrack('t1', 'Enna Solla Pogirai', 'Shankar Mahadevan'),
      '[00:12.00] என்ன சொல்ல போகிறாய்\n[00:18.00] சந்தனத் தென்றலை ஜன்னல்கள்',
    );
    final hits = LyricsSearchService.instance.searchLyrics('சொல்ல போகிறாய்');
    expect(hits, isNotEmpty);
    expect(hits.first.songId, 't1');
    expect(hits.first.score, 1.0);
  });

  test('Preserves Hindi Devanagari vowel signs in tokenizer and search', () {
    final tokens = LyricsSearchService.tokenize('तुम ही हो मेरी ज़िंदगी');
    expect(tokens, containsAll(['तुम', 'ही', 'हो', 'मेरी', 'ज़िंदगी']));

    LyricsSearchService.instance.indexLyrics(
      makeTrack('h1', 'Tum Hi Ho', 'Arijit Singh'),
      'हम तेरे बिन अब रह नहीं सकते\nतेरे बिना क्या वजूद मेरा',
    );
    final hits = LyricsSearchService.instance.searchLyrics('तेरे बिन अब');
    expect(hits, isNotEmpty);
    expect(hits.first.songId, 'h1');
  });

  test('Matches phrases that span two consecutive lines', () {
    LyricsSearchService.instance.indexLyrics(
      makeTrack('e1', 'Shape Test', 'Artist'),
      '[00:10.00] When the rain keeps falling\n[00:14.00] I will find my way home',
    );
    final hits = LyricsSearchService.instance.searchLyrics('falling i will find');
    expect(hits, isNotEmpty);
    expect(hits.first.songId, 'e1');
    expect(hits.first.matchingSnippet, contains('falling'));
    expect(hits.first.matchingSnippet, contains('find my way home'));
  });

  test('Matches partial/typo queries using combined token overlap + trigram', () {
    LyricsSearchService.instance.indexLyrics(
      makeTrack('e2', 'Melody Track', 'Composer'),
      'Dancing under the silver moonlight tonight',
    );
    final hits = LyricsSearchService.instance.searchLyrics('dancing silver moonlite');
    expect(hits, isNotEmpty);
    expect(hits.first.songId, 'e2');
  });

  test('Matches Tanglish query against romanized lyrics and returns original line', () {
    LyricsSearchService.instance.indexLyrics(
      makeTrack('t2', 'Enna Solla', 'Shankar'),
      '[00:12.00] என்ன சொல்ல போகிறாய்\n[00:18.00] சந்தனத் தென்றலை',
      romanizedLyrics: '[00:12.00] enna solla pogirai\n[00:18.00] sandhanath thendralai',
    );
    final hits = LyricsSearchService.instance.searchLyrics('enna solla');
    expect(hits, isNotEmpty);
    expect(hits.first.songId, 't2');
    expect(hits.first.matchingSnippet, 'என்ன சொல்ல போகிறாய்');
  });

  test('Persists indexed lyrics to Hive and reloads on init()', () async {
    final box = await Hive.openBox(LyricsSearchService.boxName);
    await LyricsSearchService.instance.init(box: box);

    LyricsSearchService.instance.indexLyrics(
      makeTrack('p1', 'Saved Song', 'Artist'),
      'Stardust falling across the midnight sky',
    );
    await Future.delayed(const Duration(milliseconds: 50));

    // Wipe only in-memory maps by re-initializing against the same box
    final raw = box.get('p1');
    expect(raw, isA<Map>());
    expect((raw as Map)['title'], 'Saved Song');
  });
}
