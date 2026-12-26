part of '../audio_queue_handler.dart';

extension QueueSkipExt on AudioQueueHandler {
  Future<void> _skipToNextImpl({bool isUserInitiated = true, bool bypassTransitionLock = false}) async {
    if (!isUserInitiated && SleepTimerService.instance.stopAtEndOfTrack) {
      _isTransitioning = false;
      SleepTimerService.instance.triggerSleepNow();
      return;
    }
    if (!bypassTransitionLock && !isUserInitiated && _isTransitioning) {
      AppLogger.log('AudioQueueHandler', 'skipToNext ignored: transition currently in progress');
      return;
    }
    final acquiredLock = !_isTransitioning;
    _isTransitioning = true;

    bool promotedFromCrossfade = false;
    bool didManualFadeOut = false;
    try {
      if (isUserInitiated) {
        _lastCompletedTrackId = null;
        if (_crossfadeEngine.isCrossfading) {
          promotedFromCrossfade = true;
          await _crossfadeEngine.cancelCrossfade(promoteCommittedStandby: true);
        } else if (!PartySyncCoordinator.isActive &&
            SettingsManager.isDualPlayerCrossfadeEnabled &&
            _effectiveLoopMode != LoopMode.one) {
          final outgoing = _currentTrack?.toSong();
          final incomingEntity = nextTrack;
          if (outgoing != null &&
              incomingEntity != null &&
              _crossfadeEngine.canStartDualCrossfade(
                  nextSongId: incomingEntity.id)) {
            final incomingSong = incomingEntity.toSong();
            final expectedToken = _sessionToken;
            final standbySource = _crossfadeEngine.standbyPlaylistSource;
            _volumeWatchdogTimer?.cancel();
            _fadeToken++;
            final outgoingListenedSec = player.position.inSeconds;
            final crossfadeSec = SettingsManager.crossfadeSeconds;
            final bool switched;
            if (crossfadeSec > 0 && player.playing) {
              // Cap manual skip crossfade at min(crossfadeSeconds, 2s) for snappy, crash-safe skips.
              final skipFadeMs = (crossfadeSec * 1000).clamp(250, 2000);
              switched = await _crossfadeEngine.startDualCrossfade(
                outgoing: outgoing,
                incoming: incomingSong,
                outgoingNorm: getEffectiveVolumeForSong(outgoing),
                incomingNorm: getEffectiveVolumeForSong(incomingSong),
                durationMs: skipFadeMs,
                onSwapCommitted: () => _commitDualCrossfadeAdvance(
                  expectedSongId: incomingEntity.id,
                  expectedSessionToken: expectedToken,
                  standbyPlaylistSource: standbySource,
                  allowDuringTransition: true,
                ),
                onSwapRollback: () {
                  if (!_isDisposed && _currentTrack != null) {
                    unawaited(_playTrackEntity(_currentTrack!));
                  }
                },
                onCrossfadeCompleted: () {
                  if (!_isDisposed && currentSong != null) {
                    _startVolumeWatchdog(currentSong);
                    preloadUpcomingTracks();
                  }
                },
              );
            } else {
              switched = await _crossfadeEngine.activatePreloadedStandby(
                incoming: incomingSong,
                incomingNorm: getEffectiveVolumeForSong(incomingSong),
                onSwapCommitted: () => _commitDualCrossfadeAdvance(
                  expectedSongId: incomingEntity.id,
                  expectedSessionToken: expectedToken,
                  standbyPlaylistSource: standbySource,
                  allowDuringTransition: true,
                ),
                onCompleted: () {
                  if (!_isDisposed && currentSong != null) {
                    _startVolumeWatchdog(currentSong);
                    preloadUpcomingTracks();
                  }
                },
              );
            }
            if (switched) {
              NextTrackStrategyFactory.recordSkip(
                outgoing,
                listenedSeconds: outgoingListenedSec,
              );
              if (outgoingListenedSec >= 30) {
                _lastCompletedSeedSong = outgoing;
              }
              return;
            }
          }
          if (SettingsManager.crossfadeSeconds > 0 && player.playing) {
            didManualFadeOut = true;
            await _crossfadeEngine
                .smoothFadeVolumeTo(player, 0.0, durationMs: 250)
                .timeout(const Duration(milliseconds: 400), onTimeout: () {});
          }
        }
      }

      if (_currentTrack != null) {
        final listenedSec = player.position.inSeconds;
        if (isUserInitiated && !promotedFromCrossfade) {
          NextTrackStrategyFactory.recordSkip(_currentTrack!.toSong(), listenedSeconds: listenedSec);
          if (listenedSec >= 30) {
            _lastCompletedSeedSong = _currentTrack!.toSong();
          }
        } else if (!isUserInitiated) {
          _lastCompletedSeedSong = _currentTrack!.toSong();
        }
      }

      if (!isUserInitiated && _effectiveLoopMode == LoopMode.one) {
        if (_currentTrack != null) {
          _isAdvancing = false;
          _crossfadeEngine.reset();
          _hasEnforcedInitialVolume = false;
          _lastCompletedTrackId = null;
          final targetVol = getEffectiveVolumeForSong(_currentTrack!.toSong());
          await player.setVolume(targetVol);
          await player.seek(Duration.zero);
          player.play().catchError((e, st) => AppLogger.recordError(e, st, context: 'loop one play'));
          return;
        }
      }

      // 1. If currently playing track was from user queue and is still at index 0, pop it
      if (_currentTrack != null && _currentTrackIsFromUserQueue && _userQueue.isNotEmpty && _userQueue.first.id == _currentTrack!.id) {
        _userQueue.removeAt(0);
      }

      // 2. If _userQueue still has items, play _userQueue.first (popping it)
      if (_userQueue.isNotEmpty) {
        final next = _userQueue.removeAt(0);
        if (_currentTrack != null) {
          final previous = _currentTrack!;
          final listenedSec = player.position.inSeconds;
          NextTrackStrategyFactory.recordTransition(
            previous.toSong(),
            next.toSong(),
            isPositive: !isUserInitiated || listenedSec >= 30,
          );
          _playbackHistory.add(previous);
          if (!_actuallyPlayedInSession.any((t) => t.id == previous.id)) {
            _actuallyPlayedInSession.add(previous);
          }
        }
        _currentTrack = next;
        _currentTrackIsFromUserQueue = true;
        await _playTrackEntity(next);
        return;
      }

      // 3. _userQueue is empty:
      // When transitioning from a user-queued track, user tracks do NOT exist in _contextQueue.
      // Do NOT call _contextQueue.indexOf(currentTrack).
      // Instead, cleanly RESUME _contextQueue at _contextIndex + 1.
      // DO NOT call next_track_strategy unless _contextIndex + 1 >= _contextQueue.length.
      final hasNextContext = _isShuffleEnabled
          ? (_contextIndex + 1 < _contextShuffleIndices.length)
          : (_contextIndex + 1 < _contextQueue.length);

      if (hasNextContext) {
        _contextIndex++;
        final next = _isShuffleEnabled
            ? _contextQueue[_contextShuffleIndices[_contextIndex]]
            : _contextQueue[_contextIndex];
        if (_currentTrack != null) {
          final previous = _currentTrack!;
          final listenedSec = player.position.inSeconds;
          NextTrackStrategyFactory.recordTransition(
            previous.toSong(),
            next.toSong(),
            isPositive: !isUserInitiated || listenedSec >= 30,
          );
          _playbackHistory.add(previous);
          if (!_actuallyPlayedInSession.any((t) => t.id == previous.id)) {
            _actuallyPlayedInSession.add(previous);
          }
        }
        _currentTrack = next;
        _currentTrackIsFromUserQueue = false;
        await _playTrackEntity(next);
        return;
      }

      // 4. End of context queue reached (_contextIndex + 1 >= _contextQueue.length): Check LoopMode.all
      if (_effectiveLoopMode == LoopMode.all && _contextQueue.isNotEmpty) {
        await handleRepeatAllLoop();
        return;
      }

      _isAdvancing = false;

      // Restore volume if a manual fade-out ran and there is no next track.
      if (didManualFadeOut && _currentTrack != null) {
        await player.setVolume(getEffectiveVolumeForSong(_currentTrack!.toSong()));
      }

      // 5. Autoplay replenishment ONLY when at EOF (_contextIndex + 1 >= _contextQueue.length)
      if (SettingsManager.isAutoplayEnabled &&
          !SleepTimerService.instance.isActive &&
          _currentTrack != null &&
          isAudioHandlerInitialized) {
        await audioHandler.handleAutoplayQueueEnd(_lastCompletedSeedSong ?? _currentTrack!.toSong());
      }
    } finally {
      if (acquiredLock) {
        _isTransitioning = false;
      }
    }
  }
}
