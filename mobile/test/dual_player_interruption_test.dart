import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/logic/audio_queue_handler.dart';
import 'package:paatu_padava_mobile/logic/crossfade_engine.dart';
import 'package:paatu_padava_mobile/services/audio/active_player_facade.dart';
import 'package:paatu_padava_mobile/services/storage/settings_manager.dart';

class _InterruptionMockPlayer implements AudioPlayer {
  double currentVolume = 1.0;
  double currentSpeed = 1.0;
  bool isPlaying = false;
  bool wasStopped = false;
  bool wasDisposed = false;
  Duration currentPos = Duration.zero;
  Duration? currentDur = const Duration(seconds: 180);
  LoopMode currentLoopMode = LoopMode.off;
  ProcessingState currentProcessingState = ProcessingState.ready;
  int? currentIdx = 0;

  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration?>.broadcast();
  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _loopCtrl = StreamController<LoopMode>.broadcast();
  final _indexCtrl = StreamController<int?>.broadcast();
  final _seqCtrl = StreamController<SequenceState?>.broadcast();
  final _eventCtrl = StreamController<PlaybackEvent>.broadcast();

  void emitPlaybackError(Object err) {
    if (!_eventCtrl.isClosed) _eventCtrl.addError(err, StackTrace.current);
  }

  void emitPosition(Duration pos) {
    currentPos = pos;
    if (!_posCtrl.isClosed) _posCtrl.add(pos);
  }

  void emitPlayerState(bool playing, ProcessingState proc) {
    isPlaying = playing;
    currentProcessingState = proc;
    if (!_stateCtrl.isClosed) _stateCtrl.add(PlayerState(playing, proc));
    if (!_playingCtrl.isClosed) _playingCtrl.add(playing);
  }

  @override
  double get volume => currentVolume;

  @override
  double get speed => currentSpeed;

  @override
  bool get playing => isPlaying;

  @override
  Duration get position => currentPos;

  @override
  Duration? get duration => currentDur;

  @override
  Duration get bufferedPosition => currentDur ?? Duration.zero;

  @override
  PlayerState get playerState => PlayerState(isPlaying, currentProcessingState);

  @override
  ProcessingState get processingState => currentProcessingState;

  @override
  LoopMode get loopMode => currentLoopMode;

  @override
  int? get currentIndex => currentIdx;

  @override
  SequenceState? get sequenceState => null;

  @override
  int? get androidAudioSessionId => null;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<Duration?> get durationStream => _durCtrl.stream;

  @override
  Stream<Duration> get bufferedPositionStream => _posCtrl.stream;

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;

  @override
  Stream<PlayerState> get playerStateStream => _stateCtrl.stream;

  @override
  Stream<LoopMode> get loopModeStream => _loopCtrl.stream;

  @override
  Stream<int?> get currentIndexStream => _indexCtrl.stream;

  @override
  Stream<SequenceState?> get sequenceStateStream => _seqCtrl.stream;

  @override
  Stream<PlaybackEvent> get playbackEventStream => _eventCtrl.stream;

  @override
  Stream<int?> get androidAudioSessionIdStream => const Stream.empty();

  @override
  Future<void> setVolume(double volume) async {
    currentVolume = volume;
  }

  @override
  Future<void> setSpeed(double speed) async {
    currentSpeed = speed;
  }

  @override
  Future<void> setLoopMode(LoopMode mode) async {
    currentLoopMode = mode;
    if (!_loopCtrl.isClosed) _loopCtrl.add(mode);
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (position != null) currentPos = position;
    if (index != null) currentIdx = index;
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    currentIdx = initialIndex ?? 0;
    currentPos = initialPosition ?? Duration.zero;
    return currentDur;
  }

  @override
  Future<void> play() async {
    isPlaying = true;
    wasStopped = false;
    emitPlayerState(true, ProcessingState.ready);
  }

  @override
  Future<void> pause() async {
    isPlaying = false;
    emitPlayerState(false, ProcessingState.ready);
  }

  @override
  Future<void> stop() async {
    isPlaying = false;
    wasStopped = true;
    emitPlayerState(false, ProcessingState.idle);
  }

  @override
  Future<void> dispose() async {
    wasDisposed = true;
    await _posCtrl.close();
    await _durCtrl.close();
    await _stateCtrl.close();
    await _playingCtrl.close();
    await _loopCtrl.close();
    await _indexCtrl.close();
    await _seqCtrl.close();
    await _eventCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _InterruptionMockPlayer p1;
  late _InterruptionMockPlayer p2;
  late ActivePlayerFacade facade;
  late AudioQueueHandler handler;

  final songA = Song(
    id: 'song_a',
    title: 'Song A',
    artist: 'Artist A',
    coverUrl: '',
    duration: 180,
    streamUrl: 'https://example.com/a.mp4',
  );
  final songB = Song(
    id: 'song_b',
    title: 'Song B',
    artist: 'Artist B',
    coverUrl: '',
    duration: 180,
    streamUrl: 'https://example.com/b.mp4',
  );
  final songC = Song(
    id: 'song_c',
    title: 'Song C',
    artist: 'Artist C',
    coverUrl: '',
    duration: 180,
    streamUrl: 'https://example.com/c.mp4',
  );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('paatu_dual_int_test_');
    Hive.init(tempDir.path);
    await Hive.openBox(SettingsManager.boxName);
    await SettingsManager.init();
    await SettingsManager.setCrossfadeSeconds(5);
    await SettingsManager.setDualPlayerCrossfadeEnabled(true);

    p1 = _InterruptionMockPlayer();
    p2 = _InterruptionMockPlayer();
    facade = ActivePlayerFacade(initialPlayer: p1);
    facade.getOrCreateStandby(() => p2);
    handler = AudioQueueHandler(
      player: p1,
      playerFacade: facade,
    );
  });

  tearDown(() async {
    handler.dispose();
    await facade.dispose();
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('loadQueue mid-crossfade cancels fade, stops standby, and never swaps back', () async {
    await handler.loadQueue([songA, songB], initialIndex: 0, autoPlay: true);
    await handler.crossfadeEngine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse(songB.streamUrl!)),
    );

    final started = await handler.crossfadeEngine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 1.0,
      incomingNorm: 1.0,
      durationMs: 400,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );
    expect(started, isTrue);
    expect(handler.crossfadeEngine.isCrossfading, isTrue);
    expect(facade.activePlayer, same(p2));
    expect(p2.isPlaying, isTrue);

    await handler.loadQueue([songC], initialIndex: 0, autoPlay: true);
    expect(handler.crossfadeEngine.isCrossfading, isFalse);
    expect(p1.isPlaying, isFalse);
    expect(handler.currentSong?.id, songC.id);

    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(handler.currentSong?.id, songC.id);
    expect(facade.activePlayer, same(p2));
  });

  test('ProcessingState.ready during active crossfade does not reset outgoing volume to 1.0', () async {
    await handler.loadQueue([songA, songB], initialIndex: 0, autoPlay: true);
    await handler.crossfadeEngine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse(songB.streamUrl!)),
    );

    await handler.crossfadeEngine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 1.0,
      incomingNorm: 1.0,
      durationMs: 600,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );

    await Future<void>.delayed(const Duration(milliseconds: 200));
    final fadedVolume = p2.currentVolume;
    expect(fadedVolume, lessThan(0.95));

    p2.emitPlayerState(true, ProcessingState.ready);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(p2.currentVolume, lessThan(0.95));

    await handler.crossfadeEngine.cancelCrossfade(snapActiveToFull: false);
  });

  test('LoopMode.one prevents dual-player crossfade even when crossfadeSeconds > 0', () async {
    await handler.loadQueue([songA, songB], initialIndex: 0, autoPlay: true);
    await handler.crossfadeEngine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse(songB.streamUrl!)),
    );
    await p1.setLoopMode(LoopMode.one);

    p1.emitPosition(const Duration(seconds: 177));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(handler.crossfadeEngine.isCrossfading, isFalse);
    expect(p2.isPlaying, isFalse);
  });

  test('pauseAll and stopAll stop both active and standby during crossfade', () async {
    await handler.loadQueue([songA, songB], initialIndex: 0, autoPlay: true);
    await handler.crossfadeEngine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse(songB.streamUrl!)),
    );

    await handler.crossfadeEngine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 1.0,
      incomingNorm: 1.0,
      durationMs: 600,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );

    await handler.crossfadeEngine.pauseCrossfade();
    await facade.pauseAll();
    expect(p1.isPlaying, isFalse);
    expect(p2.isPlaying, isFalse);

    await handler.crossfadeEngine.cancelCrossfade(snapActiveToFull: false);
    await facade.stopAll();
    expect(p1.wasStopped, isTrue);
    expect(p2.wasStopped, isTrue);
  });

  test('manual skipToNext reuses preloaded standby and releases outgoing buffer after swap', () async {
    await handler.loadQueue([songA, songB], initialIndex: 0, autoPlay: true);
    await handler.crossfadeEngine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse(songB.streamUrl!)),
    );
    expect(handler.crossfadeEngine.canStartDualCrossfade(nextSongId: songB.id), isTrue);

    await handler.skipToNext(isUserInitiated: true);
    expect(handler.crossfadeEngine.isCrossfading, isTrue);

    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (handler.crossfadeEngine.isCrossfading &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(handler.currentSong?.id, songB.id);
    expect(facade.activePlayer, same(p2));
    expect(p1.wasStopped, isTrue);
    expect(facade.standbyPlayer, same(p1));
  });

  test('skipToPrevious on first track within 3s with crossfade restores volume instead of muting', () async {
    await handler.loadQueue([songA, songB], initialIndex: 0, autoPlay: true);
    p1.currentPos = const Duration(seconds: 1);

    await handler.skipToPrevious();
    expect(handler.currentSong?.id, songA.id);
    expect(p1.currentPos, Duration.zero);
    expect(
      p1.currentVolume,
      closeTo(handler.getEffectiveVolumeForSong(songA), 0.01),
    );
  });

  test('post-swap error does not dispose active player', () async {
    await handler.loadQueue([songA, songB], initialIndex: 0, autoPlay: true);
    await handler.crossfadeEngine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse(songB.streamUrl!)),
    );

    await handler.crossfadeEngine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 1.0,
      incomingNorm: 1.0,
      durationMs: 600,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );

    expect(facade.activePlayer, same(p2));
    p1.emitPlaybackError(PlatformException(code: '0', message: 'Source error', details: {'index': 0}));
    await handler.crossfadeEngine.cancelCrossfade(snapActiveToFull: true);
    await Future<void>.delayed(Duration.zero);

    expect(p2.wasDisposed, isFalse);
    expect(p1.wasDisposed, isFalse);
  });

  test('volume watchdog does not overwrite active crossfade ramp', () async {
    await handler.loadQueue([songA, songB], initialIndex: 0, autoPlay: true);
    await handler.crossfadeEngine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse(songB.streamUrl!)),
    );

    await handler.crossfadeEngine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 1.0,
      incomingNorm: 1.0,
      durationMs: 800,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );

    await Future<void>.delayed(const Duration(milliseconds: 280));
    expect(handler.crossfadeEngine.isCrossfading, isTrue);
    // Mid-crossfade, p2 should not be snapped to 1.0 by the watchdog
    expect(p2.currentVolume, lessThan(0.95));
  });
}
