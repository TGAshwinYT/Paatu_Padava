import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import '../domain/models/song.dart';
import '../services/audio/active_player_facade.dart';
import '../services/storage/settings_manager.dart';
import 'beat_match_engine.dart';

import 'package:paatu_padava_mobile/services/platform/app_logger.dart';

part 'crossfade_ramps_ext.dart';

/// Calculation engine for constant acoustic power crossfade transitions.
class EqualPowerCurve {
  /// Computes equal-power volumes (outgoing, incoming) for normalized progress [t] in [0.0, 1.0].
  static (double outgoing, double incoming) calculate(double t) {
    final clampedT = t.clamp(0.0, 1.0);
    final theta = (math.pi / 2.0) * clampedT;
    final outgoing = math.cos(theta);
    final incoming = math.sin(theta);
    return (outgoing, incoming);
  }

  /// Alternative smooth quadratic curve: (1 - t)^2 and t^2.
  static (double outgoing, double incoming) calculateQuadratic(double t) {
    final clampedT = t.clamp(0.0, 1.0);
    final outgoing = math.pow(1.0 - clampedT, 2).toDouble();
    final incoming = math.pow(clampedT, 2).toDouble();
    return (outgoing, incoming);
  }
}

/// Status of an active crossfade transition.
enum CrossfadeState {
  idle,
  fadingOut,
  crossfading,
  completed,
}

/// Studio-grade Dual-Player Crossfade & DJ Automix Engine.
class CrossfadeEngine {
  final AudioPlayer primaryPlayer;
  final ActivePlayerFacade? facade;
  final AudioPlayer Function()? standbyFactory;

  CrossfadeState _state = CrossfadeState.idle;
  Timer? _fadeTimer;
  Completer<void>? _fadeCompleter;
  Timer? _tempoRampTimer;
  Timer? _orchestratorTimer;

  int _preloadAttemptToken = 0;
  int _transitionToken = 0;
  int _transportOpToken = 0;
  VoidCallback? _onSwapRollback;

  String? _preloadedSongId;
  bool _isPreloadedReady = false;
  String? _inFlightPreloadSongId;
  ConcatenatingAudioSource? _standbyPlaylistSource;
  bool _isPaused = false;
  int _elapsedCrossfadeMs = 0;
  final Stopwatch _crossfadeClock = Stopwatch();
  int _totalCrossfadeMs = 0;
  double _outgoingNorm = 1.0;
  double _incomingNorm = 1.0;
  bool _swapCommitted = false;
  VoidCallback? _onCrossfadeCompleted;

  BeatMatchPlan? _activeBeatMatchPlan;
  String? _lastPreparedPairKey;
  BeatMatchPlan? get activeBeatMatchPlan => _activeBeatMatchPlan;

  final ValueNotifier<CrossfadeState> stateNotifier =
      ValueNotifier<CrossfadeState>(CrossfadeState.idle);

  CrossfadeEngine({
    required this.primaryPlayer,
    this.facade,
    this.standbyFactory,
  });

  AudioPlayer get _activePlayer => facade?.activePlayer ?? primaryPlayer;
  CrossfadeState get state => _state;
  bool get isCrossfading => _state == CrossfadeState.crossfading;
  bool get isSwapCommitted => _swapCommitted;
  String? get preloadedSongId => _preloadedSongId;
  bool get isStandbyReady => _isPreloadedReady && facade?.standbyPlayer != null;
  ConcatenatingAudioSource? get standbyPlaylistSource => _standbyPlaylistSource;

  void _setState(CrossfadeState next) {
    _state = next;
    stateNotifier.value = next;
  }

  void _cancelFadeTimer() {
    _fadeTimer?.cancel();
    _fadeTimer = null;
    final c = _fadeCompleter;
    _fadeCompleter = null;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  /// Prepares an intelligent Automix transition plan before reaching track end.
  void prepareTransition({
    required Song outgoing,
    required Song? incoming,
  }) {
    if (!SettingsManager.isBeatMatchEnabled) {
      _activeBeatMatchPlan = null;
      _lastPreparedPairKey = null;
      return;
    }

    final pairKey = '${outgoing.id}->${incoming?.id ?? ''}';
    if (_lastPreparedPairKey == pairKey && _activeBeatMatchPlan != null) {
      return;
    }
    _lastPreparedPairKey = pairKey;
    _activeBeatMatchPlan = BeatMatchEngine.planTransition(
      outgoing: outgoing,
      incoming: incoming,
      phraseBeats: SettingsManager.transitionPhraseBeats,
    );
  }

  /// Preloads [source] onto the lazy standby player (paused at volume 0.0).
  Future<void> preloadStandby({
    required String songId,
    required AudioSource source,
  }) async {
    if (facade == null || standbyFactory == null) return;
    if (_state == CrossfadeState.crossfading) return;
    if (_preloadedSongId == songId && _isPreloadedReady) return;
    if (_inFlightPreloadSongId == songId) return;

    final attempt = ++_preloadAttemptToken;
    _inFlightPreloadSongId = songId;
    try {
      final standby = facade!.getOrCreateStandby(standbyFactory!);
      if (standby == null) return;
      if (_inFlightPreloadSongId == songId && _preloadedSongId != null && _preloadedSongId != songId) {
        try {
          await standby.stop();
        } catch (e) {
          AppLogger.debug('CrossfadeEngine', 'Standby pre-load stop notice: $e');
        }
        if (attempt != _preloadAttemptToken || _state == CrossfadeState.crossfading) {
          return;
        }
      }
      _preloadedSongId = songId;
      _isPreloadedReady = false;
      final playlistSource = source is ConcatenatingAudioSource
          ? source
          : ConcatenatingAudioSource(children: [source], useLazyPreparation: true);
      _standbyPlaylistSource = playlistSource;
      await standby.setVolume(0.0);
      if (attempt != _preloadAttemptToken || _state == CrossfadeState.crossfading) {
        return;
      }
      await standby.setAudioSource(playlistSource, preload: true);
      if (attempt != _preloadAttemptToken || _state == CrossfadeState.crossfading) {
        return;
      }
      await standby.pause();
      if (attempt != _preloadAttemptToken || _state == CrossfadeState.crossfading) {
        return;
      }
      _isPreloadedReady = true;
      AppLogger.log('CrossfadeEngine', 'Standby preloaded for songId=$songId');
    } catch (e) {
      if (attempt == _preloadAttemptToken) {
        _preloadedSongId = null;
        _isPreloadedReady = false;
        _standbyPlaylistSource = null;
      }
      AppLogger.log(
          'CrossfadeEngine', 'Standby preload failed (will fallback to gapless): $e');
    } finally {
      if (attempt == _preloadAttemptToken) {
        _inFlightPreloadSongId = null;
      }
    }
  }

  /// Clears any preloaded standby track when the upcoming queue changes.
  Future<void> invalidateStandby() async {
    if (_state == CrossfadeState.crossfading) return;
    _preloadAttemptToken++;
    _inFlightPreloadSongId = null;
    _preloadedSongId = null;
    _isPreloadedReady = false;
    _standbyPlaylistSource = null;
    final standby = facade?.standbyPlayer;
    if (standby != null) {
      try {
        await standby.stop();
      } catch (e) {
        AppLogger.debug('CrossfadeEngine', 'invalidateStandby stop notice: $e');
      }
    }
  }

  bool canStartDualCrossfade({required String? nextSongId}) {
    return facade != null &&
        nextSongId != null &&
        _preloadedSongId == nextSongId &&
        _isPreloadedReady &&
        facade!.standbyPlayer != null &&
        _state == CrossfadeState.idle;
  }

  /// Starts a true overlapping dual-player equal-power crossfade.
  ///
  /// [onSwapCommitted] fires only after standby playback starts and returns
  /// `false` if the queue state became stale, triggering immediate rollback.
  Future<bool> startDualCrossfade({
    required Song outgoing,
    required Song incoming,
    required double outgoingNorm,
    required double incomingNorm,
    required int durationMs,
    required bool Function() onSwapCommitted,
    VoidCallback? onSwapRollback,
    required VoidCallback onCrossfadeCompleted,
  }) async {
    if (!canStartDualCrossfade(nextSongId: incoming.id)) {
      return false;
    }
    final standby = facade?.standbyPlayer;
    if (standby == null) return false;

    final outgoingPlayer = _activePlayer;
    final txToken = ++_transitionToken;
    _transportOpToken++;
    _orchestratorTimer?.cancel();
    _cancelFadeTimer();
    _tempoRampTimer?.cancel();

    _outgoingNorm = outgoingNorm.clamp(0.0, 1.0);
    _incomingNorm = incomingNorm.clamp(0.0, 1.0);
    _totalCrossfadeMs = durationMs.clamp(250, 12000);
    _elapsedCrossfadeMs = 0;
    _isPaused = false;
    _swapCommitted = false;
    _onSwapRollback = onSwapRollback;
    _onCrossfadeCompleted = onCrossfadeCompleted;
    _setState(CrossfadeState.crossfading);

    prepareTransition(outgoing: outgoing, incoming: incoming);
    final BeatMatchPlan? plan = _activeBeatMatchPlan;

    if (txToken != _transitionToken || _state != CrossfadeState.crossfading) {
      return false;
    }
    if (_isPaused) {
      await cancelCrossfade(snapActiveToFull: true);
      return false;
    }

    AppLogger.log(
      'CrossfadeEngine',
      'Starting ${_totalCrossfadeMs}ms dual-player crossfade: "${outgoing.title}" -> "${incoming.title}"',
    );

    bool playFailed = false;
    StreamSubscription<PlayerState>? startupSub;
    try {
      await standby.setVolume(0.0);
      if (txToken != _transitionToken || _state != CrossfadeState.crossfading) {
        return false;
      }
      if (_isPaused) {
        await cancelCrossfade(snapActiveToFull: true);
        return false;
      }
      unawaited(
        standby.play().catchError((Object e) {
          playFailed = true;
          AppLogger.log('CrossfadeEngine', 'Standby play async error: $e');
          if (txToken == _transitionToken &&
              _state == CrossfadeState.crossfading) {
            final wasCommitted = _swapCommitted;
            final rollback = _onSwapRollback;
            final expectedTx = _transitionToken + 1;
            unawaited(cancelCrossfade().then((_) {
              if (wasCommitted && _transitionToken == expectedTx) {
                rollback?.call();
              }
            }));
          }
        }),
      );
      if (!(standby.playing &&
              standby.playerState.processingState == ProcessingState.ready) &&
          !playFailed) {
        final readyCompleter = Completer<void>();
        startupSub = standby.playerStateStream.listen(
          (state) {
            if (txToken != _transitionToken ||
                _state != CrossfadeState.crossfading) {
              if (!readyCompleter.isCompleted) readyCompleter.complete();
              return;
            }
            if (state.playing &&
                state.processingState == ProcessingState.ready) {
              if (!readyCompleter.isCompleted) readyCompleter.complete();
            }
          },
          onError: (Object e) {
            AppLogger.debug('CrossfadeEngine', 'playerStateStream wait notice: $e');
            if (!readyCompleter.isCompleted) readyCompleter.complete();
          },
        );
        try {
          await readyCompleter.future.timeout(const Duration(milliseconds: 500));
        } on TimeoutException {
          // Verify standby state below.
        } finally {
          await startupSub.cancel();
          startupSub = null;
        }
      }
      if (txToken != _transitionToken || _state != CrossfadeState.crossfading) {
        return false;
      }
      final proc = standby.playerState.processingState;
      if (playFailed ||
          !standby.playing ||
          (proc != ProcessingState.ready && proc != ProcessingState.buffering)) {
        await cancelCrossfade(snapActiveToFull: true);
        return false;
      }
    } catch (e) {
      await startupSub?.cancel();
      AppLogger.log('CrossfadeEngine', 'Standby play failed, falling back: $e');
      if (txToken == _transitionToken && _state == CrossfadeState.crossfading) {
        await cancelCrossfade(snapActiveToFull: true);
      }
      return false;
    }

    const int tickMs = 50;
    bool tickInFlight = false;
    _crossfadeClock
      ..reset()
      ..start();
    _orchestratorTimer =
        Timer.periodic(const Duration(milliseconds: tickMs), (timer) async {
      if (txToken != _transitionToken || _state != CrossfadeState.crossfading) {
        timer.cancel();
        return;
      }
      if (_isPaused || tickInFlight) return;

      tickInFlight = true;
      try {
        _elapsedCrossfadeMs = _crossfadeClock.elapsedMilliseconds;
        final t = (_elapsedCrossfadeMs / _totalCrossfadeMs).clamp(0.0, 1.0);
        final (outRatio, inRatio) = (plan != null)
            ? BeatMatchEngine.calculateAutomixCurve(t)
            : EqualPowerCurve.calculate(t);

        try {
          await outgoingPlayer
              .setVolume((_outgoingNorm * outRatio).clamp(0.0, 1.0));
          if (txToken != _transitionToken ||
              _state != CrossfadeState.crossfading) {
            timer.cancel();
            return;
          }
          await standby.setVolume((_incomingNorm * inRatio).clamp(0.0, 1.0));
        } catch (e) {
          AppLogger.log('CrossfadeEngine', 'Crossfade tick volume error: $e');
        }

        if (t >= 1.0 &&
            txToken == _transitionToken &&
            _state == CrossfadeState.crossfading) {
          timer.cancel();
          await _completeDualCrossfade(
            outgoingPlayer,
            incoming,
            txToken,
            onSwapCommitted: onSwapCommitted,
          );
        }
      } finally {
        tickInFlight = false;
      }
    });

    return true;
  }

  Future<void> _completeDualCrossfade(
    AudioPlayer outgoingPlayer,
    Song incoming,
    int txToken, {
    required bool Function() onSwapCommitted,
  }) async {
    if (txToken != _transitionToken || _state != CrossfadeState.crossfading) {
      return;
    }

    final committed = onSwapCommitted();
    if (!committed) {
      AppLogger.log('CrossfadeEngine',
          'Crossfade swap rejected by queue state -> cancelling cleanly');
      await cancelCrossfade(snapActiveToFull: true);
      return;
    }

    // Swap roles BEFORE stopping outgoingPlayer so its stop/idle events
    // are dropped by ActivePlayerFacade's generation guard.
    facade?.swapRoles();
    _preloadedSongId = null;
    _isPreloadedReady = false;
    _standbyPlaylistSource = null;
    _swapCommitted = true;
    _setState(CrossfadeState.completed);

    try {
      await outgoingPlayer.stop();
      await outgoingPlayer.setVolume(1.0);
      await outgoingPlayer.setSpeed(1.0);
    } catch (e) {
      AppLogger.log('CrossfadeEngine', 'Outgoing player stop error: $e');
    }

    if (txToken != _transitionToken) return;

    await onIncomingTrackStarted(
      _activePlayer,
      isCurrent: () => txToken == _transitionToken,
    );
    if (txToken != _transitionToken) return;
    _lastPreparedPairKey = null;
    _setState(CrossfadeState.idle);

    AppLogger.log(
        'CrossfadeEngine', 'Crossfade completed -> active="${incoming.title}"');
    final cb = _onCrossfadeCompleted;
    _onCrossfadeCompleted = null;
    cb?.call();
  }

  Future<void> pauseCrossfade() async {
    if (_state != CrossfadeState.crossfading) return;
    final txToken = _transitionToken;
    final opToken = ++_transportOpToken;
    _isPaused = true;
    _crossfadeClock.stop();
    try {
      await _activePlayer.pause();
    } catch (e) {
      AppLogger.debug('CrossfadeEngine', 'pauseCrossfade active notice: $e');
    }
    if (opToken != _transportOpToken || txToken != _transitionToken) {
      return;
    }
    try {
      await facade?.standbyPlayer?.pause();
    } catch (e) {
      AppLogger.debug('CrossfadeEngine', 'pauseCrossfade standby notice: $e');
    }
  }

  Future<void> resumeCrossfade() async {
    if (_state != CrossfadeState.crossfading) return;
    final txToken = _transitionToken;
    final opToken = ++_transportOpToken;
    final standby = facade?.standbyPlayer;
    try {
      unawaited(
        _activePlayer.play().catchError((Object e) {
          AppLogger.debug('CrossfadeEngine', 'resume active play notice: $e');
        }),
      );
      if (standby != null) {
        unawaited(
          standby.play().catchError((Object e) {
            AppLogger.debug('CrossfadeEngine', 'resume standby play notice: $e');
            if (txToken == _transitionToken &&
                _state == CrossfadeState.crossfading) {
              final wasCommitted = _swapCommitted;
              final rollback = _onSwapRollback;
              final expectedTx = _transitionToken + 1;
              unawaited(cancelCrossfade().then((_) {
                if (wasCommitted && _transitionToken == expectedTx) {
                  rollback?.call();
                }
              }));
            }
          }),
        );
      }
    } catch (e) {
      AppLogger.debug('CrossfadeEngine', 'resumeCrossfade notice: $e');
    }
    if (opToken == _transportOpToken &&
        txToken == _transitionToken &&
        _state == CrossfadeState.crossfading) {
      _isPaused = false;
      _crossfadeClock.start();
    }
  }

  Future<void> cancelCrossfade({
    bool snapActiveToFull = true,
    bool promoteCommittedStandby = false,
  }) async {
    final previousState = _state;
    final myTxToken = ++_transitionToken;
    _transportOpToken++;
    _preloadAttemptToken++;
    _inFlightPreloadSongId = null;
    _orchestratorTimer?.cancel();
    _cancelFadeTimer();
    _tempoRampTimer?.cancel();
    _crossfadeClock
      ..stop()
      ..reset();
    final pendingCompletedCb = previousState == CrossfadeState.completed
        ? _onCrossfadeCompleted
        : null;
    _onCrossfadeCompleted = null;
    _onSwapRollback = null;
    _isPaused = false;

    final wasCommitted = _swapCommitted;
    _swapCommitted = false;
    _preloadedSongId = null;
    _isPreloadedReady = false;
    _standbyPlaylistSource = null;
    _activeBeatMatchPlan = null;
    final standby = facade?.standbyPlayer;

    if (promoteCommittedStandby && wasCommitted && standby != null) {
      final outgoingPlayer = _activePlayer;
      facade?.swapRoles();
      try {
        await outgoingPlayer.stop();
      } catch (e) {
        AppLogger.debug(
            'CrossfadeEngine', 'cancelCrossfade promote stop notice: $e');
      }
      try {
        await outgoingPlayer.setVolume(1.0);
        await outgoingPlayer.setSpeed(1.0);
      } catch (e) {
        AppLogger.debug(
            'CrossfadeEngine', 'cancelCrossfade promote reset notice: $e');
      }
      try {
        await _activePlayer.setVolume(_incomingNorm);
        await _activePlayer.setSpeed(1.0);
      } catch (e) {
        AppLogger.debug(
            'CrossfadeEngine', 'cancelCrossfade promote restore notice: $e');
      }
    } else {
      if (standby != null) {
        try {
          await standby.stop();
        } catch (e) {
          AppLogger.debug(
              'CrossfadeEngine', 'cancelCrossfade standby stop notice: $e');
        }
        try {
          await standby.setVolume(0.0);
          await standby.setSpeed(1.0);
        } catch (e) {
          AppLogger.debug(
              'CrossfadeEngine', 'cancelCrossfade standby mute notice: $e');
        }
      }

      if (snapActiveToFull && previousState != CrossfadeState.idle) {
        final targetRestore = previousState == CrossfadeState.completed
            ? _incomingNorm
            : _outgoingNorm;
        try {
          await _activePlayer.setVolume(targetRestore);
          await _activePlayer.setSpeed(1.0);
        } catch (e) {
          AppLogger.debug(
              'CrossfadeEngine', 'cancelCrossfade active restore notice: $e');
        }
      }
    }

    if (myTxToken == _transitionToken) {
      _setState(CrossfadeState.idle);
    }
    pendingCompletedCb?.call();
  }

  void reset() {
    final wasCrossfading = _state == CrossfadeState.crossfading;
    _transitionToken++;
    _transportOpToken++;
    _preloadAttemptToken++;
    _inFlightPreloadSongId = null;
    _orchestratorTimer?.cancel();
    _cancelFadeTimer();
    _tempoRampTimer?.cancel();
    _crossfadeClock
      ..stop()
      ..reset();
    _activeBeatMatchPlan = null;
    _onCrossfadeCompleted = null;
    _onSwapRollback = null;
    _swapCommitted = false;
    _preloadedSongId = null;
    _isPreloadedReady = false;
    _standbyPlaylistSource = null;
    _isPaused = false;
    _setState(CrossfadeState.idle);

    final standby = facade?.standbyPlayer;
    if (standby != null) {
      try {
        unawaited(standby.stop().catchError((Object e) {
          AppLogger.debug('CrossfadeEngine', 'reset standby stop notice: $e');
        }));
        unawaited(standby.setVolume(0.0).catchError((Object e) {
          AppLogger.debug('CrossfadeEngine', 'reset standby vol notice: $e');
        }));
        unawaited(standby.setSpeed(1.0).catchError((Object e) {
          AppLogger.debug('CrossfadeEngine', 'reset standby speed notice: $e');
        }));
      } catch (e) {
        AppLogger.debug('CrossfadeEngine', 'reset standby notice: $e');
      }
    }
    try {
      if (wasCrossfading) {
        unawaited(_activePlayer.setVolume(_outgoingNorm).catchError((Object e) {
          AppLogger.debug('CrossfadeEngine', 'reset active vol notice: $e');
        }));
      }
      unawaited(_activePlayer.setSpeed(1.0).catchError((Object e) {
        AppLogger.debug('CrossfadeEngine', 'reset active speed notice: $e');
      }));
    } catch (e) {
      AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
    }
  }

  void dispose() {
    _transitionToken++;
    _preloadAttemptToken++;
    _inFlightPreloadSongId = null;
    _orchestratorTimer?.cancel();
    _cancelFadeTimer();
    _tempoRampTimer?.cancel();
    stateNotifier.dispose();
  }
}
