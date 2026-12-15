part of 'crossfade_engine.dart';

extension CrossfadeRampsExt on CrossfadeEngine {
  /// Executes an equal-power or beat-matched fade-out as track approaches end (single-player fallback).
  void applyEqualPowerFadeOut({
    required Duration position,
    required Duration duration,
    required double baseTargetVolume,
  }) {
    if (_state == CrossfadeState.crossfading) return;
    final crossfadeSec = SettingsManager.crossfadeSeconds;
    final plan = _activeBeatMatchPlan;

    final effectiveTransitionMs =
        (plan != null && SettingsManager.isBeatMatchEnabled)
            ? plan.transitionDurationMs
            : (crossfadeSec * 1000);

    if (effectiveTransitionMs <= 0) return;

    final remaining = duration - position;
    if (remaining.inMilliseconds > effectiveTransitionMs ||
        remaining.inMilliseconds < 150) {
      return;
    }

    final progress = 1.0 -
        (remaining.inMilliseconds / effectiveTransitionMs.toDouble())
            .clamp(0.0, 1.0);

    if (plan != null &&
        plan.hasTempoAdjustment &&
        plan.speedMultiplierA != 1.0) {
      try {
        if ((_activePlayer.speed - plan.speedMultiplierA).abs() > 0.005) {
          unawaited(
            _activePlayer.setSpeed(plan.speedMultiplierA).catchError((Object e) {
              AppLogger.debug('CrossfadeEngine', 'setSpeed notice: $e');
            }),
          );
        }
      } catch (e) {
        AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
      }
    }

    final (outgoingVolRatio, _) = plan != null
        ? BeatMatchEngine.calculateAutomixCurve(progress)
        : EqualPowerCurve.calculate(progress);

    final effectiveVol = (baseTargetVolume * outgoingVolRatio).clamp(0.0, 1.0);

    try {
      unawaited(
        _activePlayer.setVolume(effectiveVol).catchError((Object e) {
          AppLogger.debug('CrossfadeEngine', 'setVolume notice: $e');
        }),
      );
    } catch (e) {
      AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
    }
  }

  /// Handles incoming track initialization with tempo matching and smooth recovery ramp.
  Future<void> onIncomingTrackStarted(
    AudioPlayer player, {
    bool Function()? isCurrent,
  }) async {
    final plan = _activeBeatMatchPlan;
    if (plan != null &&
        plan.hasTempoAdjustment &&
        plan.speedMultiplierB != 1.0) {
      try {
        await player.setSpeed(plan.speedMultiplierB);
      } catch (e) {
        AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
      }
      if (isCurrent != null && !isCurrent()) return;
      smoothRampSpeed(player, targetSpeed: 1.0, durationMs: 3000);
    }
  }

  /// Smoothly restores playback speed to [targetSpeed] using 100ms micro-increments.
  void smoothRampSpeed(
    AudioPlayer player, {
    double targetSpeed = 1.0,
    int durationMs = 3000,
  }) {
    _tempoRampTimer?.cancel();
    double startSpeed = 1.0;
    try {
      startSpeed = player.speed;
    } catch (e) {
      AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
    }
    if ((startSpeed - targetSpeed).abs() < 0.005) {
      try {
        unawaited(
          player.setSpeed(targetSpeed).catchError((Object e) {
            AppLogger.debug('CrossfadeEngine', 'setSpeed notice: $e');
          }),
        );
      } catch (e) {
        AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
      }
      return;
    }

    const intervalMs = 100;
    final totalSteps = (durationMs / intervalMs).round().clamp(5, 30);
    int currentStep = 0;

    _tempoRampTimer =
        Timer.periodic(const Duration(milliseconds: intervalMs), (timer) {
      currentStep++;
      final t = (currentStep / totalSteps).clamp(0.0, 1.0);
      final currentSpeed = startSpeed + (targetSpeed - startSpeed) * t;

      try {
        unawaited(
          player
              .setSpeed(double.parse(currentSpeed.toStringAsFixed(4)))
              .catchError((Object e) {
            AppLogger.debug('CrossfadeEngine', 'ramp setSpeed notice: $e');
          }),
        );
      } catch (e) {
        AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
      }

      if (currentStep >= totalSteps) {
        timer.cancel();
        try {
          unawaited(
            player.setSpeed(targetSpeed).catchError((Object e) {
              AppLogger.debug('CrossfadeEngine', 'ramp final setSpeed notice: $e');
            }),
          );
        } catch (e) {
          AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
        }
      }
    });
  }

  /// Smoothly fades a player's volume from its current level to [targetVolume]
  /// over [durationMs] using high-frequency 40ms sinusoidal steps.
  Future<void> smoothFadeVolumeTo(
    AudioPlayer player,
    double targetVolume, {
    int durationMs = 800,
  }) async {
    _cancelFadeTimer();
    double currentVol = 1.0;
    try {
      currentVol = player.volume;
    } catch (e) {
      AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
    }
    if ((currentVol - targetVolume).abs() < 0.02 || durationMs <= 50) {
      try {
        await player.setVolume(targetVolume);
      } catch (e) {
        AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
      }
      return;
    }

    final completer = Completer<void>();
    _fadeCompleter = completer;
    final steps = (durationMs / 40).round().clamp(5, 50);
    int currentStep = 0;

    _fadeTimer = Timer.periodic(const Duration(milliseconds: 40), (timer) async {
      if (_fadeCompleter != completer || completer.isCompleted) {
        timer.cancel();
        return;
      }
      currentStep++;
      final t = currentStep / steps;
      final smoothedT = (1.0 - math.cos(math.pi * t)) / 2.0;
      final stepVol = currentVol + (targetVolume - currentVol) * smoothedT;

      if (currentStep >= steps) {
        timer.cancel();
        _fadeTimer = null;
        try {
          await player.setVolume(targetVolume.clamp(0.0, 1.0));
        } catch (e) {
          AppLogger.debug('CrossfadeEngine', 'Terminal setVolume notice: $e');
        }
        if (_fadeCompleter == completer) _fadeCompleter = null;
        if (!completer.isCompleted) completer.complete();
      } else {
        try {
          unawaited(
            player.setVolume(stepVol.clamp(0.0, 1.0)).catchError((Object e) {
              AppLogger.debug('CrossfadeEngine', 'Step setVolume notice: $e');
            }),
          );
        } catch (e) {
          AppLogger.debug('CrossfadeEngine', 'Handled exception: $e');
        }
      }
    });

    return completer.future;
  }
}
