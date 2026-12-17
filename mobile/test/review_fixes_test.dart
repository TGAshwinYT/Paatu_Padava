import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:paatu_padava_mobile/domain/models/lyrics_state.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/logic/crossfade_engine.dart';
import 'package:paatu_padava_mobile/logic/language_detector.dart';
import 'package:paatu_padava_mobile/logic/queue/backend_recommendation_enricher.dart';
import 'package:paatu_padava_mobile/services/audio/active_player_facade.dart';
import 'package:paatu_padava_mobile/services/audio/player_handler.dart';
import 'package:paatu_padava_mobile/services/network/api_client.dart';
import 'package:paatu_padava_mobile/services/storage/settings_manager.dart';
import 'package:paatu_padava_mobile/ui/screens/player/lyrics_screen.dart';
import 'package:paatu_padava_mobile/ui/widgets/lyrics/sync_to_lyric_pill.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('LanguageDetector.isLanguageCompatible allows unknown-language YouTube tracks', () {
    final unknownTrack = Song(
      id: 'dQw4w9WgXcQ',
      title: 'Mystery Ballad',
      artist: 'Unknown Indie Artist',
      coverUrl: '',
      duration: 210,
      source: 'youtube',
    );
    expect(LanguageDetector.isLanguageCompatible(unknownTrack, 'tamil'), isTrue);
    expect(LanguageDetector.isLanguageCompatible(unknownTrack, 'hindi'), isTrue);
  });

  test('ActivePlayerFacade.swapRoles emits currentIndex and sequenceState snapshots', () async {
    final p1 = AudioPlayer();
    final p2 = AudioPlayer();
    final facade = ActivePlayerFacade(initialPlayer: p1);
    facade.getOrCreateStandby(() => p2);

    final indexEvents = <int?>[];
    final seqEvents = <SequenceState?>[];
    final sub1 = facade.currentIndexStream.listen(indexEvents.add);
    final sub2 = facade.sequenceStateStream.listen(seqEvents.add);

    await Future<void>.delayed(Duration.zero);
    facade.swapRoles();
    await Future<void>.delayed(Duration.zero);

    expect(indexEvents.length, greaterThanOrEqualTo(2));
    expect(seqEvents.length, greaterThanOrEqualTo(2));

    await sub1.cancel();
    await sub2.cancel();
    await facade.dispose();
  });

  test('CrossfadeEngine.prepareTransition caches plan for identical track pair', () {
    final p = AudioPlayer();
    final engine = CrossfadeEngine(primaryPlayer: p);
    final prev = SettingsManager.beatMatchedTransitionsNotifier.value;
    SettingsManager.beatMatchedTransitionsNotifier.value = true;

    final a = Song(id: 'a', title: 'Track A', artist: 'Artist', coverUrl: '', duration: 200);
    final b = Song(id: 'b', title: 'Track B', artist: 'Artist', coverUrl: '', duration: 200);

    engine.prepareTransition(outgoing: a, incoming: b);
    final firstPlan = engine.activeBeatMatchPlan;
    expect(firstPlan, isNotNull);

    engine.prepareTransition(outgoing: a, incoming: b);
    expect(identical(engine.activeBeatMatchPlan, firstPlan), isTrue);

    SettingsManager.beatMatchedTransitionsNotifier.value = prev;
    engine.dispose();
  });

  test('RateLimitNotice seq increments for consecutive identical messages', () {
    final seen = <int>[];
    void listener() {
      final v = ApiClient.rateLimitNotice.value;
      if (v != null) seen.add(v.seq);
    }

    ApiClient.rateLimitNotice.addListener(listener);
    ApiClient.rateLimitNotice.value = const RateLimitNotice(1, 'Too many requests.');
    ApiClient.rateLimitNotice.value = const RateLimitNotice(2, 'Too many requests.');
    ApiClient.rateLimitNotice.removeListener(listener);

    expect(seen, [1, 2]);
  });

  testWidgets('LyricsScreen detects PointerScrollEvent and resets on song change', (tester) async {
    audioHandler = PaatuAudioHandler();
    final songA = Song(
      id: 'song_a',
      title: 'Song A',
      artist: 'Artist A',
      coverUrl: '',
      duration: 180,
    );
    final songB = Song(
      id: 'song_b',
      title: 'Song B',
      artist: 'Artist B',
      coverUrl: '',
      duration: 180,
    );
    const lrc = '[00:05.00] Line 1\n[00:10.00] Line 2\n[00:15.00] Line 3';
    audioHandler.currentSongNotifier.value = songA;
    audioHandler.currentLyricsNotifier.value = lrc;
    audioHandler.lyricsStateNotifier.value = const LyricsState.loaded(lrc);

    await tester.pumpWidget(MaterialApp(home: LyricsScreen(initialSong: songA)));
    await tester.pump(const Duration(milliseconds: 100));

    final listCenter = tester.getCenter(find.byType(ListView));
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(listCenter));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await tester.pump();

    final pill = tester.widget<SyncToLyricPill>(find.byType(SyncToLyricPill));
    expect(pill.visible, isTrue);

    audioHandler.currentSongNotifier.value = songB;
    await tester.pump();

    final pillAfterSongChange = tester.widget<SyncToLyricPill>(find.byType(SyncToLyricPill));
    expect(pillAfterSongChange.visible, isFalse);
    audioHandler.queueHandler.dispose();
  });

  test('ApiClient.fetchRecommendations opens circuit breaker after 2 failures', () async {
    ApiClient.resetRecommendationBreaker();
    int calls = 0;

    Future<http.Response> failingGet(Uri uri, Map<String, String> headers, Duration timeout) async {
      calls++;
      return http.Response('error', 503);
    }

    await ApiClient.fetchRecommendations('s1', httpGetOverride: failingGet);
    expect(ApiClient.isRecommendationBreakerOpen(), isFalse);
    await ApiClient.fetchRecommendations('s1', httpGetOverride: failingGet);
    expect(ApiClient.isRecommendationBreakerOpen(), isTrue);

    // Subsequent call short-circuits in 0 ms without calling HTTP
    await ApiClient.fetchRecommendations('s1', httpGetOverride: failingGet);
    expect(calls, 2);
    ApiClient.resetRecommendationBreaker();
  });

  test('BackendRecommendationEnricher.enrich deduplicates and respects isStillValid', () async {
    final seed = Song(id: 'seed1', title: 'Seed Song', artist: 'Anirudh', coverUrl: '', duration: 200, language: 'Tamil');
    final existing = Song(id: 'ex1', title: 'Existing Track', artist: 'Yuvan', coverUrl: '', duration: 190, language: 'Tamil');
    final fresh = Song(id: 'ml1', title: 'Fresh ML Track', artist: 'AR Rahman', coverUrl: '', duration: 210, language: 'Tamil');

    List<Song> spliced = [];
    await BackendRecommendationEnricher.enrich(
      seedSong: seed,
      existingSongs: [existing],
      isStillValid: () => true,
      onEnriched: (tracks) => spliced = tracks,
      fetchOverride: (_, __, ___) async => [existing, fresh],
    );
    expect(spliced.map((s) => s.id).toList(), ['ml1']);

    // Stale epoch discards results
    List<Song> staleSpliced = [];
    await BackendRecommendationEnricher.enrich(
      seedSong: seed,
      existingSongs: const [],
      isStillValid: () => false,
      onEnriched: (tracks) => staleSpliced = tracks,
      fetchOverride: (_, __, ___) async => [fresh],
    );
    expect(staleSpliced, isEmpty);
  });
}
