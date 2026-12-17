import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import '../platform/app_logger.dart';

/// Stable facade over an active [AudioPlayer] and an optional lazy standby [AudioPlayer].
///
/// UI widgets, notification handlers, and [EqualizerService] subscribe to the
/// facade's switched broadcast streams so they seamlessly follow whichever
/// player is active across role swaps without re-subscribing.
class ActivePlayerFacade {
  AudioPlayer _active;
  AudioPlayer? _standby;
  bool _isDisposed = false;
  int _roleGeneration = 0;
  final Set<String> _loggedStreamErrors = <String>{};

  late final ValueNotifier<AudioPlayer> activePlayerNotifier =
      ValueNotifier<AudioPlayer>(_active);

  final _positionController = StreamController<Duration>.broadcast(sync: true);
  final _durationController = StreamController<Duration?>.broadcast(sync: true);
  final _bufferedController = StreamController<Duration>.broadcast(sync: true);
  final _playingController = StreamController<bool>.broadcast(sync: true);
  final _playerStateController =
      StreamController<PlayerState>.broadcast(sync: true);
  final _loopModeController = StreamController<LoopMode>.broadcast(sync: true);
  final _currentIndexController = StreamController<int?>.broadcast(sync: true);
  final _sequenceStateController =
      StreamController<SequenceState?>.broadcast(sync: true);
  final _playbackEventController =
      StreamController<PlaybackEvent>.broadcast(sync: true);
  final _androidSessionController =
      StreamController<int?>.broadcast(sync: true);

  final List<StreamSubscription<dynamic>> _activeSubs = [];

  ActivePlayerFacade({required AudioPlayer initialPlayer})
      : _active = initialPlayer {
    _attachStreams(_active);
  }

  AudioPlayer get activePlayer => _active;
  AudioPlayer? get standbyPlayer => _standby;
  bool get hasStandby => _standby != null;

  Stream<T> _withCurrentSnapshot<T>(
    Stream<T> stream,
    T Function() snapshotGetter,
  ) {
    return Stream<T>.multi((controller) {
      if (!_isDisposed) {
        try {
          controller.add(snapshotGetter());
        } catch (e) {
          AppLogger.debug('ActivePlayerFacade', 'Snapshot read notice: $e');
        }
      }
      final sub = stream.listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
      controller.onCancel = sub.cancel;
    }, isBroadcast: true);
  }

  Stream<Duration> get positionStream =>
      _withCurrentSnapshot(_positionController.stream, () => _active.position);
  Stream<Duration?> get durationStream =>
      _withCurrentSnapshot(_durationController.stream, () => _active.duration);
  Stream<Duration> get bufferedPositionStream => _withCurrentSnapshot(
      _bufferedController.stream, () => _active.bufferedPosition);
  Stream<bool> get playingStream =>
      _withCurrentSnapshot(_playingController.stream, () => _active.playing);
  Stream<PlayerState> get playerStateStream => _withCurrentSnapshot(
      _playerStateController.stream, () => _active.playerState);
  Stream<LoopMode> get loopModeStream =>
      _withCurrentSnapshot(_loopModeController.stream, () => _active.loopMode);
  Stream<int?> get currentIndexStream => _withCurrentSnapshot(
      _currentIndexController.stream, () => _active.currentIndex);
  Stream<SequenceState?> get sequenceStateStream => _withCurrentSnapshot(
      _sequenceStateController.stream, () => _active.sequenceState);
  Stream<PlaybackEvent> get playbackEventStream =>
      _playbackEventController.stream;
  Stream<int?> get androidAudioSessionIdStream => _withCurrentSnapshot(
      _androidSessionController.stream, () => _active.androidAudioSessionId);

  /// Returns the standby player, creating it lazily via [factory] if needed.
  /// Returns `null` if the facade has already been disposed.
  AudioPlayer? getOrCreateStandby(AudioPlayer Function() factory) {
    if (_isDisposed) return null;
    return _standby ??= factory();
  }

  /// Disposes the standby player (e.g. on idle timeout) while keeping active intact.
  Future<void> disposeStandby() async {
    final standby = _standby;
    _standby = null;
    if (standby != null) {
      try {
        await standby.dispose();
      } catch (e) {
        AppLogger.debug('ActivePlayerFacade', 'disposeStandby notice: $e');
      }
    }
  }

  /// Pauses both [activePlayer] and [standbyPlayer] (if present) so neither
  /// player can ever remain orphaned playing in the background.
  Future<void> pauseAll() async {
    try {
      await _active.pause();
    } catch (e) {
      AppLogger.debug('ActivePlayerFacade', 'pauseAll active notice: $e');
    }
    final standby = _standby;
    if (standby != null) {
      try {
        await standby.pause();
      } catch (e) {
        AppLogger.debug('ActivePlayerFacade', 'pauseAll standby notice: $e');
      }
    }
  }

  /// Stops both [activePlayer] and [standbyPlayer] (if present).
  Future<void> stopAll() async {
    try {
      await _active.stop();
    } catch (e) {
      AppLogger.debug('ActivePlayerFacade', 'stopAll active notice: $e');
    }
    final standby = _standby;
    if (standby != null) {
      try {
        await standby.stop();
      } catch (e) {
        AppLogger.debug('ActivePlayerFacade', 'stopAll standby notice: $e');
      }
    }
  }

  /// Atomically swaps [activePlayer] and [standbyPlayer], re-wiring all
  /// forwarded streams onto the new active player and rejecting queued
  /// events from the outgoing player.
  void swapRoles() {
    final nextActive = _standby;
    if (_isDisposed || nextActive == null) return;
    _roleGeneration++;
    _standby = _active;
    _active = nextActive;
    _attachStreams(_active);
    activePlayerNotifier.value = _active;
    _emitCurrentSnapshot(_active);
  }

  void _emitCurrentSnapshot(AudioPlayer p) {
    if (_isDisposed) return;
    void safeEmit<T>(String name, T Function() read, StreamController<T> ctrl) {
      try {
        if (!ctrl.isClosed) ctrl.add(read());
      } catch (e) {
        AppLogger.debug('ActivePlayerFacade', 'emit $name notice: $e');
      }
    }

    safeEmit('playing', () => p.playing, _playingController);
    safeEmit('playerState', () => p.playerState, _playerStateController);
    safeEmit('duration', () => p.duration, _durationController);
    safeEmit('position', () => p.position, _positionController);
    safeEmit('bufferedPosition', () => p.bufferedPosition, _bufferedController);
    safeEmit('loopMode', () => p.loopMode, _loopModeController);
    safeEmit('currentIndex', () => p.currentIndex, _currentIndexController);
    safeEmit('sequenceState', () => p.sequenceState, _sequenceStateController);
    safeEmit('androidAudioSessionId', () => p.androidAudioSessionId,
        _androidSessionController);
  }

  void _attachStreams(AudioPlayer p) {
    for (final sub in _activeSubs) {
      sub.cancel();
    }
    _activeSubs.clear();
    final gen = _roleGeneration;

    void listen<T>(
      String name,
      Stream<T> Function() getter,
      StreamController<T> target,
    ) {
      try {
        _activeSubs.add(
          getter().listen(
            (event) {
              if (!_isDisposed && gen == _roleGeneration && !target.isClosed) {
                target.add(event);
              }
            },
            onError: (Object err, StackTrace st) {
              if (!_isDisposed && gen == _roleGeneration && !target.isClosed) {
                target.addError(err, st);
              }
            },
          ),
        );
      } catch (e) {
        if (_loggedStreamErrors.add(name)) {
          AppLogger.debug(
              'ActivePlayerFacade', 'Stream getter "$name" notice: $e');
        }
      }
    }

    listen('positionStream', () => p.positionStream, _positionController);
    listen('durationStream', () => p.durationStream, _durationController);
    listen('bufferedPositionStream', () => p.bufferedPositionStream,
        _bufferedController);
    listen('playingStream', () => p.playingStream, _playingController);
    listen('playerStateStream', () => p.playerStateStream,
        _playerStateController);
    listen('loopModeStream', () => p.loopModeStream, _loopModeController);
    listen('currentIndexStream', () => p.currentIndexStream,
        _currentIndexController);
    listen('sequenceStateStream', () => p.sequenceStateStream,
        _sequenceStateController);
    listen('playbackEventStream', () => p.playbackEventStream,
        _playbackEventController);
    listen('androidAudioSessionIdStream', () => p.androidAudioSessionIdStream,
        _androidSessionController);
  }

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _roleGeneration++;
    for (final sub in _activeSubs) {
      await sub.cancel();
    }
    _activeSubs.clear();
    await disposeStandby();
    try {
      await _active.dispose();
    } catch (e) {
      AppLogger.debug('ActivePlayerFacade', 'Active player dispose notice: $e');
    }
    unawaited(_positionController.close());
    unawaited(_durationController.close());
    unawaited(_bufferedController.close());
    unawaited(_playingController.close());
    unawaited(_playerStateController.close());
    unawaited(_loopModeController.close());
    unawaited(_currentIndexController.close());
    unawaited(_sequenceStateController.close());
    unawaited(_playbackEventController.close());
    unawaited(_androidSessionController.close());
    activePlayerNotifier.dispose();
  }
}
