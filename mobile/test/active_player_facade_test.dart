import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:paatu_padava_mobile/services/audio/active_player_facade.dart';

class _FakeAudioPlayer implements AudioPlayer {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration?>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _loopCtrl = StreamController<LoopMode>.broadcast();
  final _indexCtrl = StreamController<int?>.broadcast();
  final _seqCtrl = StreamController<SequenceState?>.broadcast();
  final _playbackEventCtrl = StreamController<PlaybackEvent>.broadcast();
  final _sessionCtrl = StreamController<int?>.broadcast();

  bool _playing = false;
  Duration _pos = Duration.zero;
  Duration _buffered = Duration.zero;
  Duration? _dur;
  LoopMode _loopMode = LoopMode.off;
  int? _currentIndex = 0;
  SequenceState? _sequenceState;
  int? _sessionId;
  bool disposed = false;

  _FakeAudioPlayer({int? sessionId}) : _sessionId = sessionId;

  void emitPlaying(bool val) {
    _playing = val;
    _playingCtrl.add(val);
    _stateCtrl.add(PlayerState(val, ProcessingState.ready));
  }

  void emitPosition(Duration pos) {
    _pos = pos;
    _posCtrl.add(pos);
  }

  void emitBufferedPosition(Duration pos) {
    _buffered = pos;
    _bufferedCtrl.add(pos);
  }

  void emitDuration(Duration? dur) {
    _dur = dur;
    _durCtrl.add(dur);
  }

  void emitLoopMode(LoopMode mode) {
    _loopMode = mode;
    _loopCtrl.add(mode);
  }

  void emitCurrentIndex(int? index) {
    _currentIndex = index;
    _indexCtrl.add(index);
  }

  void emitPlaybackEvent(PlaybackEvent event) {
    _playbackEventCtrl.add(event);
  }

  void emitPlaybackError(Object err, [StackTrace? st]) {
    _playbackEventCtrl.addError(err, st ?? StackTrace.current);
  }

  void emitSession(int? id) {
    _sessionId = id;
    _sessionCtrl.add(id);
  }

  @override
  bool get playing => _playing;

  @override
  Duration get position => _pos;

  @override
  Duration? get duration => _dur;

  @override
  Duration get bufferedPosition => _buffered;

  @override
  PlayerState get playerState => PlayerState(_playing, ProcessingState.ready);

  @override
  LoopMode get loopMode => _loopMode;

  @override
  int? get currentIndex => _currentIndex;

  @override
  SequenceState? get sequenceState => _sequenceState;

  @override
  int? get androidAudioSessionId => _sessionId;

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<Duration?> get durationStream => _durCtrl.stream;

  @override
  Stream<Duration> get bufferedPositionStream => _bufferedCtrl.stream;

  @override
  Stream<PlayerState> get playerStateStream => _stateCtrl.stream;

  @override
  Stream<LoopMode> get loopModeStream => _loopCtrl.stream;

  @override
  Stream<int?> get currentIndexStream => _indexCtrl.stream;

  @override
  Stream<SequenceState?> get sequenceStateStream => _seqCtrl.stream;

  @override
  Stream<PlaybackEvent> get playbackEventStream => _playbackEventCtrl.stream;

  @override
  Stream<int?> get androidAudioSessionIdStream => _sessionCtrl.stream;

  @override
  Future<void> dispose() async {
    disposed = true;
    await _playingCtrl.close();
    await _posCtrl.close();
    await _durCtrl.close();
    await _bufferedCtrl.close();
    await _stateCtrl.close();
    await _loopCtrl.close();
    await _indexCtrl.close();
    await _seqCtrl.close();
    await _playbackEventCtrl.close();
    await _sessionCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('ActivePlayerFacade switches streams cleanly on swapRoles()', () async {
    final p1 = _FakeAudioPlayer(sessionId: 101);
    final p2 = _FakeAudioPlayer(sessionId: 202);
    final facade = ActivePlayerFacade(initialPlayer: p1);

    final positions = <Duration>[];
    final sessions = <int?>[];
    final posSub = facade.positionStream.listen(positions.add);
    final sesSub = facade.androidAudioSessionIdStream.listen(sessions.add);

    p1.emitPosition(const Duration(seconds: 5));
    await Future<void>.delayed(Duration.zero);
    expect(positions, [Duration.zero, const Duration(seconds: 5)]);

    // Late subscriber immediately receives current playing/playerState snapshot
    p1.emitPlaying(true);
    await Future<void>.delayed(Duration.zero);
    final lateStates = <PlayerState>[];
    final lateSub = facade.playerStateStream.listen(lateStates.add);
    await Future<void>.delayed(Duration.zero);
    expect(lateStates.first.playing, isTrue);
    await lateSub.cancel();

    final standby = facade.getOrCreateStandby(() => p2);
    expect(standby, same(p2));

    // Events on standby must NOT leak into active streams before swap
    p2.emitPosition(const Duration(seconds: 1));
    await Future<void>.delayed(Duration.zero);
    expect(positions, [Duration.zero, const Duration(seconds: 5)]);

    // Swap roles: p2 becomes active, p1 becomes standby
    p2.emitDuration(const Duration(minutes: 3));
    facade.swapRoles();
    await Future<void>.delayed(Duration.zero);

    expect(facade.activePlayer, same(p2));
    expect(facade.standbyPlayer, same(p1));
    expect(sessions.last, 202);

    // Events on old player p1 no longer reach active stream; p2 events do
    p1.emitPosition(const Duration(seconds: 99));
    p2.emitPosition(const Duration(seconds: 4));
    await Future<void>.delayed(Duration.zero);

    expect(positions.contains(const Duration(seconds: 99)), isFalse);
    expect(positions.last, const Duration(seconds: 4));

    await posSub.cancel();
    await sesSub.cancel();
    await facade.dispose();
    expect(p1.disposed, isTrue); // p1 was standby at dispose time
  });

  test('swapRoles() forwards playbackEventStream errors only from new active player', () async {
    final p1 = _FakeAudioPlayer(sessionId: 1);
    final p2 = _FakeAudioPlayer(sessionId: 2);
    final facade = ActivePlayerFacade(initialPlayer: p1);

    final errors = <Object>[];
    final indices = <int?>[];
    final loops = <LoopMode>[];

    final errSub = facade.playbackEventStream.listen(
      (_) {},
      onError: errors.add,
    );
    final idxSub = facade.currentIndexStream.listen(indices.add);
    final loopSub = facade.loopModeStream.listen(loops.add);

    p2.emitCurrentIndex(4);
    p2.emitLoopMode(LoopMode.one);
    facade.getOrCreateStandby(() => p2);
    await Future<void>.delayed(Duration.zero);

    // Standby error before swap must NOT leak
    p2.emitPlaybackError(PlatformException(code: '0', message: 'standby-pre-swap'));
    await Future<void>.delayed(Duration.zero);
    expect(errors, isEmpty);

    facade.swapRoles();
    await Future<void>.delayed(Duration.zero);

    // Snapshot of p2 is emitted on swap
    expect(indices.last, 4);
    expect(loops.last, LoopMode.one);

    // Error on old outgoing player p1 must NOT leak after swap
    p1.emitPlaybackError(PlatformException(code: '0', message: 'stale-outgoing-error'));
    p1.emitCurrentIndex(99);
    await Future<void>.delayed(Duration.zero);
    expect(errors, isEmpty);
    expect(indices.contains(99), isFalse);

    // Error on new active player p2 MUST propagate
    p2.emitPlaybackError(PlatformException(code: '0', message: 'Source error', details: {'index': 0}));
    await Future<void>.delayed(Duration.zero);
    expect(errors.length, 1);
    expect((errors.first as PlatformException).message, 'Source error');

    await errSub.cancel();
    await idxSub.cancel();
    await loopSub.cancel();
    await facade.dispose();
  });
}
