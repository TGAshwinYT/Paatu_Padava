import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:paatu_padava_mobile/services/audio/active_player_facade.dart';

class _FakeAudioPlayer implements AudioPlayer {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration?>.broadcast();
  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _sessionCtrl = StreamController<int?>.broadcast();

  bool _playing = false;
  Duration _pos = Duration.zero;
  Duration? _dur;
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

  void emitDuration(Duration? dur) {
    _dur = dur;
    _durCtrl.add(dur);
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
  Duration get bufferedPosition => Duration.zero;

  @override
  PlayerState get playerState => PlayerState(_playing, ProcessingState.ready);

  @override
  LoopMode get loopMode => LoopMode.off;

  @override
  int? get androidAudioSessionId => _sessionId;

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<Duration?> get durationStream => _durCtrl.stream;

  @override
  Stream<Duration> get bufferedPositionStream => const Stream.empty();

  @override
  Stream<PlayerState> get playerStateStream => _stateCtrl.stream;

  @override
  Stream<LoopMode> get loopModeStream => const Stream.empty();

  @override
  Stream<int?> get currentIndexStream => const Stream.empty();

  @override
  Stream<SequenceState?> get sequenceStateStream => const Stream.empty();

  @override
  Stream<PlaybackEvent> get playbackEventStream => const Stream.empty();

  @override
  Stream<int?> get androidAudioSessionIdStream => _sessionCtrl.stream;

  @override
  Future<void> dispose() async {
    disposed = true;
    await _playingCtrl.close();
    await _posCtrl.close();
    await _durCtrl.close();
    await _stateCtrl.close();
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
}
