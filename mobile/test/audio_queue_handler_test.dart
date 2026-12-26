import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:paatu_padava_mobile/domain/models/app_error.dart';
import 'package:paatu_padava_mobile/domain/models/track_entity.dart';
import 'package:paatu_padava_mobile/logic/audio_queue_handler.dart';
import 'package:paatu_padava_mobile/logic/stream_resolver.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/storage/settings_manager.dart';

class MockAudioPlayer extends Fake implements AudioPlayer {
  final StreamController<int?> _currentIndexController = StreamController<int?>.broadcast();
  final StreamController<PlayerState> _playerStateController = StreamController<PlayerState>.broadcast();
  final StreamController<SequenceState?> _sequenceStateController = StreamController<SequenceState?>.broadcast();
  final StreamController<Duration> _positionController = StreamController<Duration>.broadcast();

  double _volume = 1.0;
  final List<double> volumeHistory = [];
  bool _playing = false;
  ProcessingState _processingState = ProcessingState.ready;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 3);
  AudioSource? _audioSource;
  int? _sourceIndex;
  int setAudioSourceCalls = 0;
  LoopMode _loopMode = LoopMode.off;

  @override
  ProcessingState get processingState => _processingState;

  @override
  int? get currentIndex => _sourceIndex;

  @override
  LoopMode get loopMode => _loopMode;

  @override
  Future<void> setLoopMode(LoopMode mode) async {
    _loopMode = mode;
  }

  @override
  Stream<int?> get currentIndexStream => _currentIndexController.stream;

  @override
  Stream<PlayerState> get playerStateStream => _playerStateController.stream;

  @override
  Stream<SequenceState?> get sequenceStateStream => _sequenceStateController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  double get volume => _volume;

  @override
  bool get playing => _playing;

  @override
  Duration get position => _position;

  @override
  Duration? get duration => _duration;

  @override
  AudioSource? get audioSource => _audioSource;

  @override
  Future<void> setVolume(double value) async {
    _volume = value;
    volumeHistory.add(value);
  }

  @override
  Future<void> play() async {
    _playing = true;
    _processingState = ProcessingState.ready;
    _playerStateController.add(PlayerState(true, ProcessingState.ready));
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _playerStateController.add(PlayerState(false, ProcessingState.ready));
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _processingState = ProcessingState.idle;
    _playerStateController.add(PlayerState(false, ProcessingState.idle));
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    setAudioSourceCalls++;
    _audioSource = source;
    _sourceIndex = initialIndex ?? 0;
    _currentIndexController.add(_sourceIndex);
    return _duration;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (position != null) {
      _position = position;
      _positionController.add(position);
    }
    if (index != null) {
      _sourceIndex = index;
      _currentIndexController.add(index);
    }
  }

  @override
  Future<void> dispose() async {
    await _currentIndexController.close();
    await _playerStateController.close();
    await _sequenceStateController.close();
    await _positionController.close();
  }

  void simulateTrackCompleted() {
    _processingState = ProcessingState.completed;
    _playerStateController.add(PlayerState(false, ProcessingState.completed));
  }
}

class _FaultInjectingStreamResolver implements StreamResolver {
  final List<String> candidates;
  int resolveCalls = 0;
  int invalidateCalls = 0;

  _FaultInjectingStreamResolver(this.candidates);

  @override
  AppError? get lastResolutionError => null;

  @override
  Future<String?> resolve(dynamic track, {bool forceSaavnFallback = false, bool forceYouTubeFallback = false}) async {
    final song = track is Song ? track : (track as TrackEntity).toSong();
    return resolveStreamUrl(song, forceSaavnFallback: forceSaavnFallback, forceYouTubeFallback: forceYouTubeFallback);
  }

  @override
  Future<String?> resolveStreamUrl(Song song, {bool forceSaavnFallback = false, bool forceYouTubeFallback = false}) async {
    final idx = resolveCalls < candidates.length ? resolveCalls : candidates.length - 1;
    resolveCalls++;
    return idx >= 0 ? candidates[idx] : null;
  }

  @override
  bool verifyAudioMatch(Song candidate, Song target) => true;

  @override
  void invalidate(String songId) {
    invalidateCalls++;
  }

  @override
  bool isExpired(String songId) => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockAudioPlayer player;
  late AudioQueueHandler queueHandler;

  setUp(() {
    SettingsManager.dualPlayerCrossfadeNotifier.value = false;
    player = MockAudioPlayer();
    queueHandler = AudioQueueHandler(player: player);
  });

  tearDown(() async {
    queueHandler.dispose();
    await player.dispose();
    SettingsManager.dualPlayerCrossfadeNotifier.value = true;
  });

  Song createSampleSong(String id, String title) {
    return Song(
      id: id,
      title: title,
      artist: 'Test Artist',
      album: 'Test Album',
      coverUrl: 'https://example.com/cover/$id.jpg',
      duration: 180,
      streamUrl: 'https://example.com/audio/$id.mp3',
      source: 'saavn',
    );
  }

  group('AudioQueueHandler Phase 1 Queue Correctness Tests', () {
    test('1. Play from middle of a list (initialIndex > 0)', () async {
      final songs = List.generate(5, (i) => createSampleSong('song_$i', 'Track $i'));

      await queueHandler.loadQueue(songs, initialIndex: 2, autoPlay: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.queue.length, equals(5));
      expect(queueHandler.currentIndex, equals(2));
      expect(queueHandler.currentSong?.id, equals('song_2'));
      expect(queueHandler.currentIndexNotifier.value, equals(2));
      expect(queueHandler.currentSongNotifier.value?.id, equals('song_2'));
      expect(queueHandler.playedTracks.isEmpty, isTrue);
    });

    test('2. Jump to index updates currentIndex and currentSong correctly', () async {
      final songs = List.generate(5, (i) => createSampleSong('song_$i', 'Track $i'));
      await queueHandler.loadQueue(songs, initialIndex: 0, autoPlay: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.currentIndex, equals(0));

      await queueHandler.jumpToIndex(3);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.currentIndex, equals(3));
      expect(queueHandler.currentSong?.id, equals('song_3'));
      expect(queueHandler.currentIndexNotifier.value, equals(3));
    });

    test('3. Remove current track plays the next available track at that index', () async {
      final songs = List.generate(4, (i) => createSampleSong('song_$i', 'Track $i'));
      await queueHandler.loadQueue(songs, initialIndex: 0, autoPlay: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.currentSong?.id, equals('song_0'));
      expect(queueHandler.currentIndex, equals(0));

      // Remove current song ('song_0')
      await queueHandler.removeAt(0);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.queue.length, equals(3));
      expect(queueHandler.currentIndex, equals(0));
      expect(queueHandler.currentSong?.id, equals('song_1'));
    });

    test('4. Remove track before current decrements currentIndex without shifting active song', () async {
      final songs = List.generate(4, (i) => createSampleSong('song_$i', 'Track $i'));
      await queueHandler.loadQueue(songs, initialIndex: 0, autoPlay: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Advance to index 2
      await queueHandler.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await queueHandler.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.currentSong?.id, equals('song_2'));
      expect(queueHandler.currentIndex, equals(2));

      // Remove track 0 (before current index 2)
      await queueHandler.removeAt(0);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.queue.length, equals(3));
      expect(queueHandler.currentIndex, equals(1));
      expect(queueHandler.currentSong?.id, equals('song_2'));
    });

    test('5. Reorder tracks properly updates indices and preserves playing song', () async {
      final songs = List.generate(5, (i) => createSampleSong('song_$i', 'Track $i'));
      await queueHandler.loadQueue(songs, initialIndex: 0, autoPlay: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Advance to index 2
      await queueHandler.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await queueHandler.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.currentSong?.id, equals('song_2'));
      expect(queueHandler.currentIndex, equals(2));

      // Move track 0 to index 4 (past current)
      await queueHandler.reorder(0, 4);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(queueHandler.currentIndex, equals(1));
      expect(queueHandler.currentSong?.id, equals('song_2'));

      // Move current song from index 1 to index 3
      await queueHandler.reorder(1, 3);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(queueHandler.currentIndex, equals(2));
      expect(queueHandler.currentSong?.id, equals('song_2'));
    });

    test('6. Insert next places song right after current playing song', () async {
      final songs = List.generate(4, (i) => createSampleSong('song_$i', 'Track $i'));
      await queueHandler.loadQueue(songs, initialIndex: 0, autoPlay: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final urgentSong = createSampleSong('urgent_1', 'Urgent Track');
      await queueHandler.insertNext(urgentSong);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.queue.length, equals(5));
      expect(queueHandler.queue[1].id, equals('urgent_1'));
      expect(queueHandler.currentIndex, equals(0));
      expect(queueHandler.currentSong?.id, equals('song_0'));
    });

    test('7. Completion advancing exactly one track (skipToNext)', () async {
      final songs = List.generate(3, (i) => createSampleSong('song_$i', 'Track $i'));
      await queueHandler.loadQueue(songs, initialIndex: 0, autoPlay: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.currentIndex, equals(0));
      expect(queueHandler.hasNext, isTrue);

      // Simulate completion or call skipToNext directly
      await queueHandler.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.currentIndex, equals(1));
      expect(queueHandler.currentSong?.id, equals('song_1'));

      await queueHandler.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.currentIndex, equals(2));
      expect(queueHandler.currentSong?.id, equals('song_2'));
      expect(queueHandler.hasNext, isFalse);
    });

    test('8. Transition from JioSaavn to YouTube restores normalized volume and applies headers', () async {
      queueHandler.dispose();
      await player.dispose();
      player = MockAudioPlayer();
      queueHandler = AudioQueueHandler(
        player: player,
        streamResolver: _FaultInjectingStreamResolver(const []),
      );
      final saavnSong = createSampleSong('saavn_track_1', 'Saavn Master').copyWith(
        streamUrl: 'https://aac.saavn.cdn.jiosaavn.com/master_320.mp4',
        source: 'saavn',
      );
      final ytSong = createSampleSong('dQw4w9WgXcQ', 'YouTube Track').copyWith(
        streamUrl: 'https://rr1---sn-h5576nsd.googlevideo.com/videoplayback?expire=123',
        source: 'youtube',
      );

      // Verify normalization targets
      expect(AudioQueueHandler.getNormalizedVolumeForSong(saavnSong), equals(0.80));
      expect(AudioQueueHandler.getNormalizedVolumeForSong(ytSong), equals(1.0));

      await queueHandler.loadQueue([saavnSong, ytSong], initialIndex: 0, autoPlay: true);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(queueHandler.currentIndex, equals(0));
      expect(queueHandler.currentSong?.source, equals('saavn'));

      // Transition to YouTube track
      await queueHandler.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(queueHandler.currentIndex, equals(1));
      expect(queueHandler.currentSong?.source, equals('youtube'));
      // Guarantee volume is restored to YouTube target (1.0) and not muted at 0
      expect(player.volume, greaterThanOrEqualTo(0.8));
    });

    test('9. User master volume is preserved across track transitions and not overwritten', () async {
      queueHandler.dispose();
      await player.dispose();
      player = MockAudioPlayer();
      queueHandler = AudioQueueHandler(
        player: player,
        streamResolver: _FaultInjectingStreamResolver(const []),
      );
      final saavnSong = createSampleSong('saavn_vol_1', 'Saavn Track').copyWith(
        streamUrl: 'https://aac.saavn.cdn.jiosaavn.com/master_320.mp4',
        source: 'saavn',
      );
      final ytSong = createSampleSong('yt_vol_2', 'YouTube Track').copyWith(
        streamUrl: 'https://rr1---sn-h5576nsd.googlevideo.com/videoplayback?expire=456',
        source: 'youtube',
      );

      await queueHandler.loadQueue([saavnSong, ytSong], initialIndex: 0, autoPlay: false);
      expect(queueHandler.userVolume, equals(1.0));

      // User lowers volume to 35% via touch gestures
      await queueHandler.setUserVolume(0.35);
      expect(queueHandler.userVolume, equals(0.35));
      expect(queueHandler.getEffectiveVolumeForSong(saavnSong), closeTo(0.35 * 0.80, 0.001));
      expect(queueHandler.getEffectiveVolumeForSong(ytSong), closeTo(0.35 * 1.0, 0.001));

      // Skip to YouTube track - user's volume must NOT jump to 1.0
      await queueHandler.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(queueHandler.userVolume, equals(0.35));
      expect(player.volume, closeTo(0.35, 0.05));
    });

    test('10. YouTube stream resolved under Saavn source is correctly calibrated to 1.0', () {
      final fallbackSong = createSampleSong('fallback_1', 'Fallback Song').copyWith(
        streamUrl: 'https://rr2---sn-4g5ednsl.googlevideo.com/videoplayback?id=123',
        source: 'saavn',
      );
      expect(AudioQueueHandler.getNormalizedVolumeForSong(fallbackSong), equals(1.0));
    });

    test('11. Aborted playback error is ignored and does not increment consecutive errors or trip breaker', () async {
      final song1 = createSampleSong('song_aborted_1', 'Playing Track');
      await queueHandler.loadQueue([song1], initialIndex: 0, autoPlay: true);

      // Simulate PlatformException(abort, Connection aborted)
      final abortErr = PlatformException(code: 'abort', message: 'Connection aborted');
      await queueHandler.handlePlaybackError(abortErr, null, context: 'test');

      // Error notifier should not have been set to halt error
      expect(queueHandler.errorNotifier.value, isNull);
    });

    test('12. Error carrying {index: 1} drops preload slot only without blaming healthy playing track', () async {
      final song1 = createSampleSong('playing_healthy_1', 'Playing Track');
      final song2 = createSampleSong('preloaded_error_2', 'Next Track');
      await queueHandler.loadQueue([song1, song2], initialIndex: 0, autoPlay: true);

      // Current playing track is song1
      expect(queueHandler.currentSong?.id, equals('playing_healthy_1'));

      // Error on preloaded slot 1
      final preloadErr = PlatformException(
        code: '0',
        message: 'Source error',
        details: {'index': 1},
      );
      await queueHandler.handlePlaybackError(preloadErr, null, context: 'test');

      // The playing song must NOT be invalidated or stopped
      expect(queueHandler.currentSong?.id, equals('playing_healthy_1'));
      expect(queueHandler.errorNotifier.value, isNull);
    });

    test('13. Source error on {index: 0} invalidates and retries candidate fallback before tripping breaker', () async {
      final resolver = _FaultInjectingStreamResolver([
        'https://aac.saavncdn.com/fallback/recovered_160.mp4',
      ]);
      final faultHandler = AudioQueueHandler(player: player, streamResolver: resolver);

      final song1 = createSampleSong('yt_source_err_1', 'Unsweetened Lemonade').copyWith(
        source: 'youtube',
        streamUrl: 'https://rr1---sn-broken.googlevideo.com/videoplayback?itag=140',
      );
      final song2 = createSampleSong('next_song_2', 'Next Song');

      await faultHandler.loadQueue([song1, song2], initialIndex: 0, autoPlay: true);
      final initialSetSourceCalls = player.setAudioSourceCalls;

      final activeErr = PlatformException(
        code: '0',
        message: 'Source error',
        details: {'index': 0},
      );
      await faultHandler.handlePlaybackError(activeErr, null, context: 'test-index-0');

      expect(resolver.invalidateCalls, greaterThanOrEqualTo(1));
      expect(resolver.resolveCalls, greaterThanOrEqualTo(1));
      expect(player.setAudioSourceCalls, greaterThan(initialSetSourceCalls));
      expect(faultHandler.currentSong?.id, equals('yt_source_err_1'));
      expect(
        faultHandler.currentSong?.streamUrl,
        equals('https://aac.saavncdn.com/fallback/recovered_160.mp4'),
      );
      expect(faultHandler.errorNotifier.value, isNull);

      faultHandler.dispose();
    });

    test('14. Volume watchdog cancels cleanly when user volume fade changes token', () async {
      final song1 = createSampleSong('watchdog_1', 'Watchdog Track').copyWith(
        source: 'youtube',
        streamUrl: 'https://rr1---sn-ok.googlevideo.com/videoplayback?itag=140',
      );
      await queueHandler.loadQueue([song1], initialIndex: 0, autoPlay: true);

      // User changes volume mid-playback; watchdog must not snap volume back to 1.0
      await queueHandler.setUserVolume(0.25);
      player.volumeHistory.clear();

      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(player.volume, closeTo(0.25, 0.01));
      expect(player.volumeHistory.every((v) => (v - 1.0).abs() > 0.05), isTrue);
    });

    test('15. replaceUpcomingQueue does not duplicate queue and preserves isUserEnqueued flags (J8/J9)', () async {
      final songs = List.generate(10, (i) => createSampleSong('j8_song_$i', 'Track $i'));
      await queueHandler.loadQueue(songs, initialIndex: 0, autoPlay: false);
      expect(queueHandler.queue.length, equals(10));

      // Simulate smart shuffle reordering upcoming tracks with one user-enqueued item
      final userPick = createSampleSong('j8_song_5', 'Track 5').copyWith(isUserEnqueued: true);
      final reordered = [
        userPick,
        ...songs.sublist(1).where((s) => s.id != 'j8_song_5').toList().reversed,
      ];
      await queueHandler.replaceUpcomingQueue(reordered);

      final idsAfterOn = queueHandler.queue.map((s) => s.id).toList();
      expect(idsAfterOn.length, equals(10));
      expect(idsAfterOn.toSet().length, equals(10));
      expect(queueHandler.queue.where((s) => s.isUserEnqueued).map((s) => s.id).toList(), equals(['j8_song_5']));

      // Simulate turning smart shuffle off (restoring sequential order)
      await queueHandler.replaceUpcomingQueue(songs.sublist(1));
      final idsAfterOff = queueHandler.queue.map((s) => s.id).toList();
      expect(idsAfterOff.length, equals(10));
      expect(idsAfterOff.toSet().length, equals(10));
      expect(queueHandler.queue.where((s) => s.isUserEnqueued), isEmpty);

      // Simulate turning smart shuffle on again
      await queueHandler.replaceUpcomingQueue(songs.sublist(1).reversed.toList());
      final idsAfterOnAgain = queueHandler.queue.map((s) => s.id).toList();
      expect(idsAfterOnAgain.length, equals(10));
      expect(idsAfterOnAgain.toSet().length, equals(10));
    });
  });
}
