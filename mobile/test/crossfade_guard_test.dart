import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/logic/crossfade_engine.dart';
import 'package:paatu_padava_mobile/services/audio/active_player_facade.dart';

class _GuardFakeAudioPlayer implements AudioPlayer {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration?>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _stateCtrl = StreamController<PlayerState>.broadcast();
  final _loopCtrl = StreamController<LoopMode>.broadcast();
  final _indexCtrl = StreamController<int?>.broadcast();
  final _seqCtrl = StreamController<SequenceState?>.broadcast();
  final _eventCtrl = StreamController<PlaybackEvent>.broadcast();
  final _sessionCtrl = StreamController<int?>.broadcast();

  double _volume = 1.0;
  double _speed = 1.0;
  bool _playing = false;
  bool disposed = false;
  bool stopped = false;

  @override
  double get volume => _volume;

  @override
  double get speed => _speed;

  @override
  bool get playing => _playing;

  @override
  Duration get position => Duration.zero;

  @override
  Duration get bufferedPosition => Duration.zero;

  @override
  Duration? get duration => const Duration(minutes: 3);

  @override
  PlayerState get playerState => PlayerState(_playing, ProcessingState.ready);

  @override
  LoopMode get loopMode => LoopMode.off;

  @override
  Future<void> setLoopMode(LoopMode mode) async {
    if (!_loopCtrl.isClosed) _loopCtrl.add(mode);
  }

  @override
  int? get currentIndex => 0;

  @override
  SequenceState? get sequenceState => null;

  @override
  int? get androidAudioSessionId => 1;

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
  Stream<PlaybackEvent> get playbackEventStream => _eventCtrl.stream;

  @override
  Stream<int?> get androidAudioSessionIdStream => _sessionCtrl.stream;

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    return const Duration(minutes: 3);
  }

  @override
  Future<void> play() async {
    _playing = true;
  }

  @override
  Future<void> pause() async {
    _playing = false;
  }

  @override
  Future<void> stop() async {
    stopped = true;
    _playing = false;
  }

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
    await _eventCtrl.close();
    await _sessionCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('CrossfadeEngine & Completer Guard Tests', () {
    test('Completer lock guard refuses self-completing future and isolates upstream errors', () async {
      Future<void> lockTail = Future<void>.value();

      Future<T> withGuardedLock<T>(Future<T> Function(Future<T> outerFuture) action) {
        final completer = Completer<T>();
        lockTail = lockTail.catchError((_) {}).then((_) async {
          try {
            final result = await action(completer.future);
            if (!completer.isCompleted) {
              if (identical(result, completer.future)) {
                completer.completeError(
                  StateError('Refused to complete future with itself'),
                );
              } else {
                completer.complete(result);
              }
            }
          } catch (e, st) {
            if (!completer.isCompleted) {
              completer.completeError(e, st);
            }
          }
        });
        return completer.future;
      }

      // 1. Upstream failure must not poison subsequent locked operations
      await expectLater(
        withGuardedLock<int>((_) async => throw StateError('upstream boom')),
        throwsStateError,
      );

      final nextVal = await withGuardedLock<int>((_) async => 42);
      expect(nextVal, equals(42));

      // 2. Guarded completion helper must refuse self-completing future cleanly
      void completeGuarded<T>(Completer<T> c, T value) {
        if (c.isCompleted) return;
        if (identical(value, c.future)) {
          c.completeError(
            StateError('Refused to complete future with itself'),
          );
        } else {
          c.complete(value);
        }
      }

      final selfCompleter = Completer<Object?>();
      completeGuarded<Object?>(selfCompleter, selfCompleter.future);
      await expectLater(
        selfCompleter.future,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Refused to complete future with itself'),
          ),
        ),
      );
    });

    test('CrossfadeEngine.reset() after swapRoles() stops outgoing player without disposing it', () async {
      final p1 = _GuardFakeAudioPlayer();
      final p2 = _GuardFakeAudioPlayer();
      final facade = ActivePlayerFacade(initialPlayer: p1);
      final engine = CrossfadeEngine(
        primaryPlayer: p1,
        facade: facade,
        standbyFactory: () => p2,
      );

      await engine.preloadStandby(
        songId: 'next_track_1',
        source: AudioSource.uri(Uri.parse('https://example.com/audio.mp3')),
      );

      facade.swapRoles();
      expect(facade.activePlayer, same(p2));
      expect(facade.standbyPlayer, same(p1));

      engine.reset();
      await Future<void>.delayed(Duration.zero);

      expect(engine.state, equals(CrossfadeState.idle));
      expect(p1.disposed, isFalse);
      expect(p1.stopped, isTrue);
      expect(p1.volume, equals(0.0));
      expect(p2.disposed, isFalse);
      expect(p2.speed, equals(1.0));

      engine.dispose();
      await facade.dispose();
    });

    test('CrossfadeEngine.reset() cancels active dual crossfade timer without firing stale completion', () async {
      final p1 = _GuardFakeAudioPlayer();
      final p2 = _GuardFakeAudioPlayer();
      final facade = ActivePlayerFacade(initialPlayer: p1);
      final engine = CrossfadeEngine(
        primaryPlayer: p1,
        facade: facade,
        standbyFactory: () => p2,
      );

      final outgoing = Song(
        id: 'song_a',
        title: 'Track A',
        artist: 'Artist A',
        album: 'Album',
        coverUrl: '',
        duration: 180,
        source: 'saavn',
      );
      final incoming = Song(
        id: 'song_b',
        title: 'Track B',
        artist: 'Artist B',
        album: 'Album',
        coverUrl: '',
        duration: 180,
        source: 'saavn',
      );

      await engine.preloadStandby(
        songId: incoming.id,
        source: AudioSource.uri(Uri.parse('https://example.com/b.mp3')),
      );

      var completed = false;
      final started = await engine.startDualCrossfade(
        outgoing: outgoing,
        incoming: incoming,
        outgoingNorm: 1.0,
        incomingNorm: 1.0,
        durationMs: 1000,
        onSwapCommitted: () => true,
        onCrossfadeCompleted: () {
          completed = true;
        },
      );
      expect(started, isTrue);
      expect(engine.state, equals(CrossfadeState.crossfading));

      engine.reset();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(engine.state, equals(CrossfadeState.idle));
      expect(completed, isFalse);
      expect(p1.disposed, isFalse);
      expect(p2.disposed, isFalse);

      engine.dispose();
      await facade.dispose();
    });
  });
}
