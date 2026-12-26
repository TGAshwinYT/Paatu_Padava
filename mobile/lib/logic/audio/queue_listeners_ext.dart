part of '../audio_queue_handler.dart';

extension QueueListenersExt on AudioQueueHandler {
  void _initStreamListenersImpl() {
    _sequenceStateSub = playerFacade.sequenceStateStream.listen((sequenceState) {
      if (sequenceState == null) return;
      final currentSource = sequenceState.currentSource;
      if (currentSource != null && currentSource.tag != null) {
        final tag = currentSource.tag;
        Song? activeSong;
        if (tag is Song) {
          activeSong = tag;
        } else if (tag is MediaItem) {
          activeSong = Song.fromMediaItem(tag);
        }
        if (activeSong != null && activeSong.id != currentSongNotifier.value?.id) {
          if (PartySyncCoordinator.isActive) return;
          currentSongNotifier.value = activeSong;
          onSongChanged?.call(activeSong);
          onQueueProgress?.call(currentIndex, queue.length);
        }
      }
    });

    _currentIndexSub = playerFacade.currentIndexStream.listen((index) {
      if (index == null ||
          _isDisposed ||
          _isTransitioning ||
          _crossfadeEngine.isCrossfading ||
          PartySyncCoordinator.isActive) {
        return;
      }
      if (index > 0) {
        String? playingId;
        if (index < _playlistSource.length) {
          final playingTag = _playlistSource.sequence[index].tag;
          playingId = (playingTag is MediaItem)
              ? playingTag.id
              : (playingTag is Song ? playingTag.id : null);
        }
        if (playingId != null) {
          if (playingId != _currentTrack?.id) {
            _advanceToNextTrackFromPlayerStream(playingId);
          }
        } else {
          _advanceToNextTrackFromPlayerStream();
        }
      }
    });

    _positionSub = playerFacade.positionStream.listen((pos) {
      if (pos > Duration.zero && player.playing) {
        _lastCompletedTrackId = null;

        if (!_hasEnforcedInitialVolume &&
            !_crossfadeEngine.isCrossfading &&
            !isDuckingOrFadingVolume) {
          _hasEnforcedInitialVolume = true;
          final targetNorm = getEffectiveVolumeForSong(currentSong);
          try {
            player.setVolume(targetNorm);
          } catch (e) {
            AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
          }
        }
      }

      if (SettingsManager.crossfadeSeconds > 0) {
        _handleCrossfade(pos);
      }

      final dur = player.duration;
      if (dur != null && dur.inSeconds > 15) {
        final progressRatio = pos.inMilliseconds / dur.inMilliseconds;
        final remainingSec = dur.inSeconds - pos.inSeconds;

        if (!_hasTriggered25PctRecs && (progressRatio >= 0.25 || remainingSec <= 15)) {
          _hasTriggered25PctRecs = true;
          AppLogger.log('AudioQueueHandler', '25% milestone reached: Candidate generation check (upcoming count: $upcomingCount).');

          final remainingUpcoming = upcomingCount;
          if (remainingUpcoming < 5 &&
              !PartySyncCoordinator.isJoiner &&
              SettingsManager.isAutoplayEnabled &&
              !SleepTimerService.instance.isActive &&
              isAudioHandlerInitialized) {
            final active = currentSong;
            if (active != null) {
              final seed = _lastCompletedSeedSong ?? active;
              AppLogger.log('AudioQueueHandler', 'Triggered sliding-window autoplay check for seed "${seed.title}" (upcoming=$remainingUpcoming)');
              audioHandler.topUpFromAutoplayPoolOrPrefetch(seed);
            }
          }
        }

        final preloadLeadSec = max(15, SettingsManager.crossfadeSeconds + 12);
        if (!_hasAttemptedStandbyPreload && (progressRatio >= 0.70 || remainingSec <= preloadLeadSec)) {
          _hasAttemptedStandbyPreload = true;
          if (hasNext && !_crossfadeEngine.isStandbyReady) {
            AppLogger.log('AudioQueueHandler', '70% milestone: retry standby preload for index + 1.');
            unawaited(preloadUpcomingTracks());
          }
        }
      }

      if (dur != null && dur.inSeconds > 4) {
        final remainingSec = dur.inSeconds - pos.inSeconds;
        if (remainingSec <= 10 &&
            !_hasSentPartyLookahead &&
            PartySyncCoordinator.isHost &&
            nextTrack != null) {
          _hasSentPartyLookahead = true;
          PartySyncCoordinator.notifyHostLookaheadPrepare(
            nextTrack!.toSong(),
            queue: queue,
            currentIndex: currentIndex + 1,
          );
        }
      }
    });

    try {
      _playbackEventSub = playerFacade.playbackEventStream.listen(
        (_) {},
        onError: (Object e, StackTrace st) async {
          final isAbort = e.toString().toLowerCase().contains('abort');
          if (!isRecovering && !isAbort) {
            AppLogger.recordError(e, st, context: 'AudioQueueHandler.playbackEventStream');
          }
          await handlePlaybackError(e, st, context: 'playbackEventStream');
        },
      );
    } catch (e) {
      AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
    }

    _playerStateSub = playerFacade.playerStateStream.listen((state) {
      onPlayStateChanged?.call(state.playing);

      if (state.playing) {
        _consecutivePlaybackErrors = 0;
        _hasRetriedCurrentTrack = false;
        cancelIdleTimer();

        if (state.processingState == ProcessingState.ready &&
            !_crossfadeEngine.isCrossfading &&
            !isDuckingOrFadingVolume) {
          final targetNorm = getEffectiveVolumeForSong(currentSong);
          try {
            player.setVolume(targetNorm);
          } catch (e) {
            AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
          }
        }
      } else if (state.processingState != ProcessingState.loading &&
          state.processingState != ProcessingState.buffering &&
          !_isPreparing &&
          !_isAdvancing &&
          !_isLoading) {
        startIdleTimer();
      }

      if (state.playing && state.processingState == ProcessingState.buffering) {
        _startBufferStallWatchdog();
      } else {
        _cancelBufferStallWatchdog();
      }

      if (!ConnectivityService.currentIsOnline && _currentTrack != null && !DownloadManager.isDownloaded(_currentTrack!.id)) {
        if (state.playing &&
            (state.processingState == ProcessingState.buffering ||
                state.processingState == ProcessingState.idle)) {
          _wasStalledByNetwork = true;
          if (player.position > Duration.zero) {
            _networkStallOffset = player.position;
          }
        } else if (!state.playing) {
          _wasStalledByNetwork = false;
        }
      }

      if (state.processingState == ProcessingState.completed) {
        unawaited(_onTrackCompleted(currentSong));
      }
    });
  }

  Future<void> _onTrackCompleted(Song? current) async {
    if (SleepTimerService.instance.stopAtEndOfTrack) {
      if (_crossfadeEngine.isCrossfading) {
        await _crossfadeEngine.cancelCrossfade(
          snapActiveToFull: false,
          promoteCommittedStandby: _crossfadeEngine.isSwapCommitted,
        );
      }
      SleepTimerService.instance.triggerSleepNow();
      return;
    }
    if (_isHandlingCompleted ||
        _isAdvancing ||
        _isTransitioning ||
        _crossfadeEngine.isCrossfading ||
        (_currentTrack != null && _lastCompletedTrackId == _currentTrack!.id)) {
      AppLogger.log(
        'AudioQueueHandler',
        'ProcessingState.completed ignored: already handling/advancing/transitioning or track ${_currentTrack?.id} already completed',
      );
      return;
    }
    _isHandlingCompleted = true;
    _isAdvancing = true;
    _lastCompletedTrackId = _currentTrack?.id;

    try {
      if (_currentTrack != null) {
        _lastCompletedSeedSong = _currentTrack!.toSong();
        if (!_actuallyPlayedInSession.any((t) => t.id == _currentTrack!.id)) {
          _actuallyPlayedInSession.add(_currentTrack!);
        }
      }

      if (current != null) {
        final dur = player.duration ?? const Duration(seconds: 180);
        if (isAudioHandlerInitialized) {
          audioHandler.smartShuffleController.recordPlaybackFeedback(
            current,
            listenedSeconds: dur.inSeconds,
            totalSeconds: dur.inSeconds,
          );
        }
      }

      if (_effectiveLoopMode == LoopMode.one && _currentTrack != null) {
        _crossfadeEngine.reset();
        _hasEnforcedInitialVolume = false;
        _lastCompletedTrackId = null;
        final targetVol = getEffectiveVolumeForSong(_currentTrack!.toSong());
        await player.setVolume(targetVol);
        await player.seek(Duration.zero);
        player.play().catchError((e, st) => AppLogger.recordError(e, st, context: 'loop one replay'));
        return;
      }

      if (SleepTimerService.instance.stopAtEndOfTrack) {
        SleepTimerService.instance.triggerSleepNow();
        return;
      }

      if (PartySyncCoordinator.isJoiner) {
        AppLogger.log('AudioQueueHandler', 'Joiner reached track end - holding for host transition barrier');
        await player.pause();
        return;
      }

      if (hasNext) {
        await skipToNext(isUserInitiated: false);
      } else if (SleepTimerService.instance.stopAtEndOfQueue) {
        SleepTimerService.instance.triggerSleepNow();
        startIdleTimer();
      } else if (_effectiveLoopMode == LoopMode.all && _contextQueue.isNotEmpty) {
        await handleRepeatAllLoop();
      } else if (SettingsManager.isAutoplayEnabled &&
          !SleepTimerService.instance.isActive &&
          current != null &&
          isAudioHandlerInitialized) {
        await audioHandler.handleAutoplayQueueEnd(_lastCompletedSeedSong ?? current);
      } else {
        startIdleTimer();
      }
    } finally {
      _isHandlingCompleted = false;
      _isAdvancing = false;
    }
  }
}
