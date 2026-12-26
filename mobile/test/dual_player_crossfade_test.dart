import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/logic/crossfade_engine.dart';
import 'package:paatu_padava_mobile/services/audio/active_player_facade.dart';

class _MockDualPlayer implements AudioPlayer {
  double currentVolume = 1.0;
  double currentSpeed = 1.0;
  bool isPlaying = false;
  bool wasStopped = false;
  bool wasDisposed = false;
  bool shouldThrowOnSetSource = false;
  bool shouldThrowOnPlay = false;

  final _posCtrl = StreamController<Duration>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _loopCtrl = StreamController<LoopMode>.broadcast();
  final _indexCtrl = StreamController<int?>.broadcast();
  final _seqCtrl = StreamController<SequenceState?>.broadcast();
  final _eventCtrl = StreamController<PlaybackEvent>.broadcast();

  void emitPlaybackError(Object err) {
    if (!_eventCtrl.isClosed) _eventCtrl.addError(err, StackTrace.current);
  }

  @override
  double get volume => currentVolume;

  @override
  double get speed => currentSpeed;

  @override
  bool get playing => isPlaying;

  @override
  Duration get position => Duration.zero;

  @override
  Duration? get duration => const Duration(minutes: 3);

  @override
  Duration get bufferedPosition => Duration.zero;

  @override
  PlayerState get playerState => PlayerState(isPlaying, ProcessingState.ready);

  @override
  LoopMode get loopMode => LoopMode.off;

  @override
  Future<void> setLoopMode(LoopMode mode) async {
    if (!_loopCtrl.isClosed) _loopCtrl.add(mode);
  }

  @override
  int? get androidAudioSessionId => null;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<Duration?> get durationStream => const Stream.empty();

  @override
  Stream<Duration> get bufferedPositionStream => _bufferedCtrl.stream;

  @override
  Stream<bool> get playingStream => const Stream.empty();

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
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    if (shouldThrowOnSetSource) {
      throw Exception('Simulated CDN 403');
    }
    return const Duration(minutes: 3);
  }

  @override
  Future<void> play() async {
    if (shouldThrowOnPlay) {
      throw Exception('Simulated AudioTrack init failed');
    }
    isPlaying = true;
    wasStopped = false;
  }

  @override
  Future<void> pause() async {
    isPlaying = false;
  }

  @override
  Future<void> stop() async {
    isPlaying = false;
    wasStopped = true;
  }

  @override
  Future<void> dispose() async {
    wasDisposed = true;
    await _posCtrl.close();
    await _bufferedCtrl.close();
    await _stateCtrl.close();
    await _loopCtrl.close();
    await _indexCtrl.close();
    await _seqCtrl.close();
    await _eventCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final songA = Song(id: 'song_a', title: 'Song A', artist: 'Artist A', coverUrl: '', duration: 180);
  final songB = Song(id: 'song_b', title: 'Song B', artist: 'Artist B', coverUrl: '', duration: 200);

  test('Dual-player crossfade preloads standby, blends volumes, swaps roles, and resets outgoing', () async {
    final p1 = _MockDualPlayer()..isPlaying = true;
    final p2 = _MockDualPlayer();
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );
    expect(engine.canStartDualCrossfade(nextSongId: songB.id), isTrue);
    expect(p2.currentVolume, 0.0);
    expect(p2.isPlaying, isFalse);

    bool swapCommitted = false;
    bool completed = false;
    final started = await engine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 0.8,
      incomingNorm: 0.9,
      durationMs: 250,
      onSwapCommitted: () {
        swapCommitted = true;
        return true;
      },
      onCrossfadeCompleted: () => completed = true,
    );

    expect(started, isTrue);
    expect(swapCommitted, isTrue);
    expect(facade.activePlayer, same(p2));
    expect(engine.isCrossfading, isTrue);
    expect(p2.isPlaying, isTrue);

    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!(completed && engine.state == CrossfadeState.idle) &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }

    expect(completed, isTrue);
    expect(swapCommitted, isTrue);
    expect(engine.state, CrossfadeState.idle);
    expect(facade.activePlayer, same(p2));
    expect(facade.standbyPlayer, same(p1));
    expect(p1.wasStopped, isTrue);
    expect(p1.currentVolume, 0.0);
    expect(p2.currentVolume, closeTo(0.9, 0.05));

    engine.dispose();
    await facade.dispose();
  });

  test('pauseCrossfade and resumeCrossfade control both active and standby players', () async {
    final p1 = _MockDualPlayer()..isPlaying = true;
    final p2 = _MockDualPlayer();
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );

    await engine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 1.0,
      incomingNorm: 1.0,
      durationMs: 400,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );

    await engine.pauseCrossfade();
    expect(p1.isPlaying, isFalse);
    expect(p2.isPlaying, isFalse);

    await engine.resumeCrossfade();
    expect(p1.isPlaying, isTrue);
    expect(p2.isPlaying, isTrue);

    await engine.cancelCrossfade();
    expect(engine.state, CrossfadeState.idle);
    expect(p1.wasStopped, isTrue);

    engine.dispose();
    await facade.dispose();
  });

  test('preloadStandby failure leaves canStartDualCrossfade false for safe fallback', () async {
    final p1 = _MockDualPlayer();
    final p2 = _MockDualPlayer()..shouldThrowOnSetSource = true;
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );
    expect(engine.canStartDualCrossfade(nextSongId: songB.id), isFalse);

    await engine.invalidateStandby();
    engine.dispose();
    await facade.dispose();
  });

  test('cancelCrossfade restores outgoingNorm and smoothFadeVolumeTo completes when cancelled', () async {
    final p1 = _MockDualPlayer()..isPlaying = true..currentVolume = 0.75;
    final p2 = _MockDualPlayer();
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    final fadeFuture = engine.smoothFadeVolumeTo(p1, 0.0, durationMs: 500);
    engine.reset();
    await fadeFuture.timeout(const Duration(milliseconds: 200));

    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );
    await engine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 0.65,
      incomingNorm: 0.95,
      durationMs: 500,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );

    await engine.cancelCrossfade();
    expect(p2.currentVolume, closeTo(0.95, 0.01));
    expect(p1.isPlaying, isFalse);
    expect(engine.state, CrossfadeState.idle);

    // Verify reset() during an active crossfade stops standby and clears preload state
    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );
    await engine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 0.7,
      incomingNorm: 0.9,
      durationMs: 500,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );
    engine.reset();
    expect(p2.isPlaying, isFalse);
    expect(p1.currentVolume, closeTo(0.9, 0.01));
    expect(engine.canStartDualCrossfade(nextSongId: songB.id), isFalse);

    engine.dispose();
    await facade.dispose();
  });

  test('ActivePlayerFacade.pauseAll and stopAll control both active and standby players', () async {
    final p1 = _MockDualPlayer()..isPlaying = true;
    final p2 = _MockDualPlayer()..isPlaying = true;
    final facade = ActivePlayerFacade(initialPlayer: p1);
    facade.getOrCreateStandby(() => p2);

    await facade.pauseAll();
    expect(p1.isPlaying, isFalse);
    expect(p2.isPlaying, isFalse);

    p1.isPlaying = true;
    p2.isPlaying = true;
    await facade.stopAll();
    expect(p1.isPlaying, isFalse);
    expect(p2.isPlaying, isFalse);
    expect(p1.wasStopped, isTrue);
    expect(p2.wasStopped, isTrue);

    await facade.dispose();
  });

  test('Concurrent preloadStandby and invalidateStandby serialize cleanly without leaving stale preload', () async {
    final p1 = _MockDualPlayer()..isPlaying = true;
    final p2 = _MockDualPlayer();
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    final f1 = engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );
    final f2 = engine.invalidateStandby();
    await Future.wait([f1, f2]);

    expect(engine.isStandbyReady, isFalse);
    expect(engine.canStartDualCrossfade(nextSongId: songB.id), isFalse);

    engine.dispose();
    await facade.dispose();
  });

  test('Standby play failure disposes standby and keeps active player playing', () async {
    final p1 = _MockDualPlayer()..isPlaying = true;
    final p2 = _MockDualPlayer();
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );
    // Force standby play() to fail with a native AudioTrack error
    p2.shouldThrowOnPlay = true;

    final started = await engine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 0.85,
      incomingNorm: 0.9,
      durationMs: 400,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );

    expect(started, isFalse);
    expect(p1.isPlaying, isTrue);
    expect(p1.currentVolume, closeTo(0.85, 0.01));
    expect(facade.standbyPlayer, isNull);
    expect(engine.state, CrossfadeState.idle);

    engine.dispose();
    await facade.dispose();
  });

  test('Post-swap outgoing error does not dispose active player or leak through facade', () async {
    final p1 = _MockDualPlayer()..isPlaying = true;
    final p2 = _MockDualPlayer();
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    final errors = <Object>[];
    final sub = facade.playbackEventStream.listen((_) {}, onError: errors.add);

    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );

    await engine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 1.0,
      incomingNorm: 1.0,
      durationMs: 600,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );

    // Emit error on the old outgoing player p1 after swapRoles() has moved active to p2
    p1.emitPlaybackError(PlatformException(code: '0', message: 'Source error', details: {'index': 0}));
    await engine.cancelCrossfade(snapActiveToFull: true);
    await Future<void>.delayed(Duration.zero);

    expect(errors, isEmpty);
    expect(facade.activePlayer, same(p2));
    expect(p2.wasDisposed, isFalse);
    expect(p1.wasDisposed, isFalse);

    await sub.cancel();
    engine.dispose();
    await facade.dispose();
  });

  test('preloadStandby error keeps standby player alive instead of disposing it', () async {
    final p1 = _MockDualPlayer()..isPlaying = true;
    final p2 = _MockDualPlayer()..shouldThrowOnSetSource = true;
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );

    expect(engine.canStartDualCrossfade(nextSongId: songB.id), isFalse);
    expect(facade.standbyPlayer, same(p2));
    expect(p2.wasDisposed, isFalse);

    engine.dispose();
    await facade.dispose();
  });

  test('activatePreloadedStandby swaps roles immediately with zero fade timer', () async {
    final p1 = _MockDualPlayer()..isPlaying = true;
    final p2 = _MockDualPlayer();
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );

    var committed = false;
    var completed = false;
    final ok = await engine.activatePreloadedStandby(
      incoming: songB,
      incomingNorm: 0.85,
      onSwapCommitted: () {
        committed = true;
        return true;
      },
      onCompleted: () => completed = true,
    );

    expect(ok, isTrue);
    expect(committed, isTrue);
    expect(completed, isTrue);
    expect(engine.state, CrossfadeState.idle);
    expect(facade.activePlayer, same(p2));
    expect(facade.standbyPlayer, same(p1));
    expect(p2.isPlaying, isTrue);
    expect(p2.currentVolume, closeTo(0.85, 0.01));
    expect(p1.wasStopped, isTrue);

    engine.dispose();
    await facade.dispose();
  });

  test('cancelCrossfade(promoteCommittedStandby: true) promotes incoming and resets outgoing to 0.0', () async {
    final p1 = _MockDualPlayer()..isPlaying = true;
    final p2 = _MockDualPlayer();
    final facade = ActivePlayerFacade(initialPlayer: p1);
    final engine = CrossfadeEngine(
      primaryPlayer: p1,
      facade: facade,
      standbyFactory: () => p2,
    );

    await engine.preloadStandby(
      songId: songB.id,
      source: AudioSource.uri(Uri.parse('https://example.com/b.mp4')),
    );
    await engine.startDualCrossfade(
      outgoing: songA,
      incoming: songB,
      outgoingNorm: 0.7,
      incomingNorm: 0.9,
      durationMs: 600,
      onSwapCommitted: () => true,
      onCrossfadeCompleted: () {},
    );

    await engine.cancelCrossfade(
      snapActiveToFull: false,
      promoteCommittedStandby: true,
    );

    expect(facade.activePlayer, same(p2));
    expect(p2.currentVolume, closeTo(0.9, 0.01));
    expect(p1.wasStopped, isTrue);
    expect(p1.currentVolume, equals(0.0));
    expect(engine.state, CrossfadeState.idle);

    engine.dispose();
    await facade.dispose();
  });
}
