part of '../audio_queue_handler.dart';

extension AudioVolumeAndIdleExt on AudioQueueHandler {
  Future<void> _ensureAudioSessionActive() async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) return;
    try {
      if (isAudioHandlerInitialized) {
        await audioHandler.ensureAudioSessionConfigured();
      }
      final session = await AudioSession.instance;
      await session.setActive(true);
    } catch (e) {
      AppLogger.log('AudioQueueHandler', 'AudioSession.setActive(true) notice: $e');
    }
  }

  void _startVolumeWatchdog(Song? song) {
    if (song == null || _isDisposed || _crossfadeEngine.isCrossfading) return;
    _volumeWatchdogTimer?.cancel();
    final startFadeToken = _fadeToken;
    int ticks = 0;
    _volumeWatchdogTimer = Timer.periodic(const Duration(milliseconds: 250), (timer) async {
      ticks++;
      if (_isDisposed ||
          _crossfadeEngine.isCrossfading ||
          startFadeToken != _fadeToken ||
          ticks > 16) {
        timer.cancel();
        return;
      }
      if (player.playing) {
        final targetNorm = getEffectiveVolumeForSong(song);
        bool isReady = false;
        try {
          isReady = player.processingState == ProcessingState.ready;
        } catch (e) {
          AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
        }

        if (isReady && startFadeToken == _fadeToken) {
          try {
            await player.setVolume(targetNorm);
          } catch (e) {
            AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
          }
          timer.cancel();
        }
      }
    });
  }

  Future<void> _fadeVolumeTo(double targetVolume, {int durationMs = 250}) async {
    if (_isDisposed || _crossfadeEngine.isCrossfading) return;
    final myToken = ++_fadeToken;
    final startVolume = player.volume;
    if ((startVolume - targetVolume).abs() < 0.02) {
      try {
        await player.setVolume(targetVolume);
      } catch (e) {
        AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
      }
      return;
    }

    const int steps = 8;
    final stepMs = (durationMs / steps).round();
    for (int i = 1; i <= steps; i++) {
      if (_isDisposed || myToken != _fadeToken) return;
      final v = startVolume + (targetVolume - startVolume) * (i / steps);
      try {
        await player.setVolume(v.clamp(0.0, 1.0));
      } catch (e) {
        AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
      }
      await Future.delayed(Duration(milliseconds: stepMs));
    }
    if (!_isDisposed && myToken == _fadeToken) {
      try {
        await player.setVolume(targetVolume);
      } catch (e) {
        AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
      }
    }
  }

  void _onNormalizationChanged() {
    final target = getEffectiveVolumeForSong(currentSong);
    _fadeVolumeTo(target, durationMs: 250);
  }

  void _onCrossfadeSettingChanged() {
    if (_isDisposed) return;
    if (SettingsManager.crossfadeSeconds > 0 &&
        nextTrack != null &&
        !_crossfadeEngine.isStandbyReady &&
        !PartySyncCoordinator.isActive) {
      unawaited(preloadUpcomingTracks().catchError((Object e) {
        AppLogger.debug('AudioQueueHandler', 'Crossfade setting preload notice: $e');
      }));
    }
  }

  void _handleCrossfade(Duration pos) {
    if (_effectiveLoopMode == LoopMode.one ||
        PartySyncCoordinator.isActive ||
        SleepTimerService.instance.stopAtEndOfTrack) {
      return;
    }
    if (_crossfadeEngine.isCrossfading) return;
    final crossfadeSec = SettingsManager.crossfadeSeconds;
    final isBeatMatch = SettingsManager.isBeatMatchEnabled;
    if (crossfadeSec <= 0 && !isBeatMatch) return;
    final duration = player.duration;
    if (duration == null || duration.inSeconds <= (crossfadeSec > 0 ? crossfadeSec * 2 : 6)) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastCrossfadeTimeMs < 80) return;
    _lastCrossfadeTimeMs = now;

    final targetNorm = getEffectiveVolumeForSong(currentSong);
    final incomingEntity = nextTrack;
    final hasNext = _userQueue.isNotEmpty ||
        (_isShuffleEnabled
            ? (_contextIndex + 1 < _contextShuffleIndices.length)
            : (_contextIndex + 1 < _contextQueue.length)) ||
        (_effectiveLoopMode == LoopMode.all && _contextQueue.isNotEmpty);
    if (crossfadeSec > 0 &&
        SettingsManager.isDualPlayerCrossfadeEnabled &&
        player.playing &&
        !_isPreparing &&
        !_isTransitioning &&
        !_isAdvancing &&
        !_isLoading &&
        hasNext &&
        incomingEntity != null) {
      final remainingMs = (duration - pos).inMilliseconds;
      final triggerMs = crossfadeSec * 1000;
      if (remainingMs <= triggerMs + 12000 &&
          !_crossfadeEngine.isStandbyReady &&
          !_hasAttemptedStandbyPreload) {
        _hasAttemptedStandbyPreload = true;
        unawaited(preloadUpcomingTracks().catchError((Object e) {
          AppLogger.debug('AudioQueueHandler', 'Standby preload notice: $e');
        }));
      }
      if (_crossfadeEngine.canStartDualCrossfade(nextSongId: incomingEntity.id) &&
          remainingMs <= triggerMs &&
          remainingMs >= 350) {
        final effectiveDurationMs = (remainingMs - 50).clamp(250, triggerMs);
        final outgoingSong = currentSong;
        final incomingSong = incomingEntity.toSong();
        final expectedToken = _sessionToken;
        final standbySource = _crossfadeEngine.standbyPlaylistSource;
        if (outgoingSong != null) {
          _volumeWatchdogTimer?.cancel();
          _fadeToken++;
          unawaited(() async {
            final started = await _crossfadeEngine.startDualCrossfade(
              outgoing: outgoingSong,
              incoming: incomingSong,
              outgoingNorm: targetNorm,
              incomingNorm: getEffectiveVolumeForSong(incomingSong),
              durationMs: effectiveDurationMs,
              onSwapCommitted: () => _commitDualCrossfadeAdvance(
                expectedSongId: incomingEntity.id,
                expectedSessionToken: expectedToken,
                standbyPlaylistSource: standbySource,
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
            if (!started && !_isDisposed) {
              final dur = player.duration;
              final completed = player.processingState == ProcessingState.completed ||
                  (dur != null && dur > Duration.zero && player.position >= dur);
              if (completed) {
                unawaited(_onTrackCompleted(currentSong).catchError((Object e, StackTrace st) {
                  AppLogger.recordError(e, st, context: 'crossfade fallback _onTrackCompleted');
                }));
              }
            }
          }().catchError((Object e, StackTrace st) {
            AppLogger.recordError(e, st, context: 'dual crossfade unawaited task');
          }));
          return;
        }
      }
    }

    if (currentSong != null) {
      _crossfadeEngine.prepareTransition(outgoing: currentSong!, incoming: nextSong);
    }
    _crossfadeEngine.applyEqualPowerFadeOut(
      position: pos,
      duration: duration,
      baseTargetVolume: targetNorm,
    );
  }

  bool _commitDualCrossfadeAdvance({
    required String expectedSongId,
    required int expectedSessionToken,
    ConcatenatingAudioSource? standbyPlaylistSource,
    bool allowDuringTransition = false,
  }) {
    if (_isDisposed ||
        (!allowDuringTransition && _isTransitioning) ||
        _sessionToken != expectedSessionToken ||
        nextTrack?.id != expectedSongId) {
      return false;
    }
    final wasTransitioning = _isTransitioning;
    _isTransitioning = true;
    try {
      _lastCompletedTrackId = _currentTrack?.id;
      if (_currentTrack != null &&
          _currentTrackIsFromUserQueue &&
          _userQueue.isNotEmpty &&
          _userQueue.first.id == _currentTrack!.id) {
        _userQueue.removeAt(0);
      }
      if (_userQueue.isNotEmpty) {
        final next = _userQueue.removeAt(0);
        if (_currentTrack != null) {
          final prev = _currentTrack!;
          NextTrackStrategyFactory.recordTransition(prev.toSong(), next.toSong(), isPositive: true);
          _playbackHistory.add(prev);
          if (!_actuallyPlayedInSession.any((t) => t.id == prev.id)) {
            _actuallyPlayedInSession.add(prev);
          }
        }
        _currentTrack = next;
        _currentTrackIsFromUserQueue = true;
      } else {
        final hasNextContext = _isShuffleEnabled
            ? (_contextIndex + 1 < _contextShuffleIndices.length)
            : (_contextIndex + 1 < _contextQueue.length);
        if (hasNextContext) {
          _contextIndex++;
          final next = _isShuffleEnabled
              ? _contextQueue[_contextShuffleIndices[_contextIndex]]
              : _contextQueue[_contextIndex];
          if (_currentTrack != null) {
            final prev = _currentTrack!;
            NextTrackStrategyFactory.recordTransition(prev.toSong(), next.toSong(), isPositive: true);
            _playbackHistory.add(prev);
            if (!_actuallyPlayedInSession.any((t) => t.id == prev.id)) {
              _actuallyPlayedInSession.add(prev);
            }
          }
          _currentTrack = next;
          _currentTrackIsFromUserQueue = false;
        } else if (_effectiveLoopMode == LoopMode.all && _contextQueue.isNotEmpty) {
          _contextIndex = 0;
          final next = (_isShuffleEnabled && _contextShuffleIndices.isNotEmpty)
              ? _contextQueue[_contextShuffleIndices[0]]
              : _contextQueue[0];
          if (_currentTrack != null) {
            final prev = _currentTrack!;
            NextTrackStrategyFactory.recordTransition(prev.toSong(), next.toSong(), isPositive: true);
            _playbackHistory.add(prev);
            if (!_actuallyPlayedInSession.any((t) => t.id == prev.id)) {
              _actuallyPlayedInSession.add(prev);
            }
          }
          _currentTrack = next;
          _currentTrackIsFromUserQueue = false;
        }
      }
      if (standbyPlaylistSource != null) {
        _playlistSource = standbyPlaylistSource;
      }
      _sessionToken++;
      _playlistBaseIndex = currentIndex;
      _hasRetriedCurrentTrack = false;
      _hasEnforcedInitialVolume = true;
      _resetTrackMilestones();
      _syncState();
      final song = currentSong;
      if (song != null) {
        unawaited(_ensureAudioSessionActive());
        onSongChanged?.call(song);
        onQueueProgress?.call(currentIndex, queue.length);
      }
      return true;
    } finally {
      _isTransitioning = wasTransitioning;
    }
  }

  Timer? get idleTimeoutTimer => _idleTimeoutTimer;
  bool get isIdleTimeoutActive => _idleTimeoutTimer != null && _idleTimeoutTimer!.isActive;

  void startIdleTimer({Duration timeout = const Duration(minutes: 15)}) {
    cancelIdleTimer();
    if (player.playing || _isLoading || _isPreparing || _isAdvancing) return;
    _idleTimeoutTimer = Timer(timeout, () {
      handleIdleRelease();
    });
    AppLogger.log('AudioQueueHandler', 'Started 15-minute idle timeout countdown');
  }

  void cancelIdleTimer() {
    if (_idleTimeoutTimer != null) {
      _idleTimeoutTimer?.cancel();
      _idleTimeoutTimer = null;
      AppLogger.log('AudioQueueHandler', 'Cancelled idle timeout countdown');
    }
  }

  Future<void> handleIdleRelease() async {
    if (player.playing || _isLoading) {
      AppLogger.log('AudioQueueHandler', 'handleIdleRelease aborted: player is still active or loading');
      cancelIdleTimer();
      return;
    }
    AppLogger.log('AudioQueueHandler', '15-minute idle timeout reached. Releasing idle resources.');
    if (_crossfadeEngine.state == CrossfadeState.idle) {
      unawaited(_crossfadeEngine.invalidateStandby());
      unawaited(playerFacade.disposeStandby());
    }
    YouTubeClient.closeIdleClient();

    try {
      final session = await AudioSession.instance;
      if (_currentTrack == null) await session.setActive(false);
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'AudioSession.setActive(false)');
    }

    try {
      if (_currentTrack == null) await BatteryOptimizationService.detachForeground();
    } catch (e) {
      AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
    }

    onIdleRelease?.call();
  }
}
