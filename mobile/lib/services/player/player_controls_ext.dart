part of '../audio/player_handler.dart';

extension PlayerControlsExt on PaatuAudioHandler {
  Future<void> _playImpl() async {
    _pausedManuallyOrNoisy = false;
    if (DesktopAudioAdapter.supportsAudioSession) {
      try {
        await ensureAudioSessionConfigured();
        final session = await AudioSession.instance;
        await session.setActive(true);
      } catch (e) {
        AppLogger.debug('PaatuAudioHandler', 'AudioSession setActive(true) error on playSong: $e');
      }
    }
    _isForegroundDowngraded = false;
    _queueHandler.cancelIdleTimer();
    if (_player.processingState == ProcessingState.idle &&
        _queueHandler.currentSong != null &&
        _queueHandler.queue.isNotEmpty) {
      final resumePos = _queueHandler.takePendingRestorePosition();
      await _queueHandler.prepareCurrentTrackAndPlay(resumePos: resumePos);
      _broadcastState();
      return;
    }
    if (_player.processingState == ProcessingState.completed) {
      if (_queueHandler.hasNext) {
        await _queueHandler.skipToNext(isUserInitiated: true);
        _broadcastState();
        return;
      }
      await _player.seek(Duration.zero);
    }
    if (_queueHandler.crossfadeEngine.isCrossfading) {
      await _queueHandler.crossfadeEngine.resumeCrossfade();
      _broadcastState();
      return;
    }
    _player.play().catchError((e) {
      AppLogger.debug('PaatuAudioHandler', 'Player play error: $e');
    });
    await applyVolumeNormalization();
    _broadcastState();
    if (PartySyncCoordinator.isHost && !_queueHandler.isPartyDrivenLoad) {
      PartySyncCoordinator.notifyHostResume();
    }
  }

  Future<void> _pauseImpl({bool isPartyDriven = false}) async {
    if (!isPartyDriven) {
      _pausedManuallyOrNoisy = true;
      _queueHandler.clearNetworkStall();
    }
    if (_queueHandler.crossfadeEngine.isCrossfading) {
      await _queueHandler.crossfadeEngine.pauseCrossfade();
    }
    await _playerFacade.pauseAll();
    _queueHandler.persistCurrentSession();
    _queueHandler.startIdleTimer();
    _broadcastState();
    if (PartySyncCoordinator.isHost && !isPartyDriven) {
      PartySyncCoordinator.notifyHostPause();
    }
    if (_isAppTaskRemoved && SettingsManager.isPersistentBackgroundPlaybackEnabled) {
      AppLogger.log('PaatuAudioHandler', 'User paused playback after app task was closed -> stopping service completely');
      await stop();
    }
  }

  Future<void> _onTaskRemovedImpl() async {
    _isAppTaskRemoved = true;
    AppLogger.log(
      'PaatuAudioHandler',
      'onTaskRemoved invoked from Android OS. persistentPlayback=${SettingsManager.isPersistentBackgroundPlaybackEnabled}, isPlaying=${_player.playing}',
    );

    if (!SettingsManager.isPersistentBackgroundPlaybackEnabled) {
      await stop();
    } else {
      if (_player.playing) {
        _isForegroundDowngraded = false;
        _broadcastState();
      } else {
        await stop();
      }
    }
  }

  Future<void> _seekImpl(Duration position, {bool isPartyDriven = false}) async {
    if (_queueHandler.crossfadeEngine.isCrossfading) {
      await _queueHandler.crossfadeEngine
          .cancelCrossfade(promoteCommittedStandby: true);
    }
    await _player.seek(position);
    _broadcastState();
    if (PartySyncCoordinator.isHost && !isPartyDriven) {
      PartySyncCoordinator.notifyHostSeek(position);
    }
  }

  Future<void> _stopImpl() async {
    _queueHandler.cancelIdleTimer();
    YouTubeClient.closeIdleClient();
    if (DesktopAudioAdapter.supportsAudioSession) {
      try {
        final session = await AudioSession.instance;
        await session.setActive(false);
      } catch (e) {
        AppLogger.debug('PaatuAudioHandler', 'AudioSession setActive(false) notice on stop: $e');
      }
    }
    await _queueHandler.crossfadeEngine.cancelCrossfade(snapActiveToFull: false);
    await _playerFacade.stopAll();
    _broadcastState();
  }

  Future<void> _toggleLoopModeImpl() async {
    final current = _player.loopMode;
    final LoopMode next;
    if (current == LoopMode.off) {
      next = LoopMode.all;
    } else if (current == LoopMode.all) {
      next = LoopMode.one;
    } else {
      next = LoopMode.off;
    }
    await _player.setLoopMode(next);
    final standby = _playerFacade.standbyPlayer;
    if (standby != null) {
      try {
        // Never set LoopMode.all on a 1-item standby player (causes Repeat-One behavior)
        await standby.setLoopMode(next == LoopMode.one ? LoopMode.one : LoopMode.off);
      } catch (e, st) {
        AppLogger.recordError(e, st, context: 'toggleLoopMode standby sync');
        await _queueHandler.crossfadeEngine.cancelCrossfade(snapActiveToFull: false);
      }
    }
    _queueHandler.persistCurrentSession();
    _broadcastState();
  }

  Future<void> _setRepeatModeImpl(AudioServiceRepeatMode repeatMode) async {
    final LoopMode next;
    switch (repeatMode) {
      case AudioServiceRepeatMode.none:
        next = LoopMode.off;
        break;
      case AudioServiceRepeatMode.one:
        next = LoopMode.one;
        break;
      case AudioServiceRepeatMode.all:
      case AudioServiceRepeatMode.group:
        next = LoopMode.all;
        break;
    }
    await _player.setLoopMode(next);
    final standby = _playerFacade.standbyPlayer;
    if (standby != null) {
      try {
        await standby.setLoopMode(next == LoopMode.one ? LoopMode.one : LoopMode.off);
      } catch (e, st) {
        AppLogger.recordError(e, st, context: 'setRepeatMode standby sync');
        await _queueHandler.crossfadeEngine.cancelCrossfade(snapActiveToFull: false);
      }
    }
    _queueHandler.persistCurrentSession();
    _broadcastState();
  }

  Future<void> _skipToNextImpl() async {
    if (PartySyncCoordinator.role == PartyRole.joiner) {
      AppLogger.log('PlayerHandler', 'skipToNext ignored on joiner device in party mode');
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastSkipTimeMs < PaatuAudioHandler._skipDebounceMs) {
      AppLogger.log('PlayerHandler', 'skipToNext ignored due to 300ms debounce lock');
      return;
    }
    _lastSkipTimeMs = now;

    final current = currentSong;
    if (current != null) {
      final pos = _player.position;
      final dur = _player.duration ?? const Duration(seconds: 180);
      _smartShuffleController.recordPlaybackFeedback(
        current,
        listenedSeconds: pos.inSeconds,
        totalSeconds: dur.inSeconds,
      );
    }
    await _queueHandler.skipToNext();
  }

  Future<void> _skipToQueueItemImpl(int index) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastSkipTimeMs < PaatuAudioHandler._skipDebounceMs) {
      AppLogger.log('PlayerHandler', 'skipToQueueItem ignored due to 300ms debounce lock');
      return;
    }
    _lastSkipTimeMs = now;

    final current = currentSong;
    if (current != null) {
      final pos = _player.position;
      final dur = _player.duration ?? const Duration(seconds: 180);
      _smartShuffleController.recordPlaybackFeedback(
        current,
        listenedSeconds: pos.inSeconds,
        totalSeconds: dur.inSeconds,
      );
      NextTrackStrategyFactory.recordSkip(current, listenedSeconds: pos.inSeconds);
    }
    await _queueHandler.jumpToIndex(index);
  }

  Future<void> _skipToQueueTrackImpl(
    TrackEntity targetTrack, {
    bool fromUserQueue = false,
    bool fromPlayedHistory = false,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastSkipTimeMs < PaatuAudioHandler._skipDebounceMs) {
      AppLogger.log('PlayerHandler', 'skipToQueueTrack ignored due to 300ms debounce lock');
      return;
    }
    _lastSkipTimeMs = now;

    final current = currentSong;
    if (current != null) {
      final pos = _player.position;
      final dur = _player.duration ?? const Duration(seconds: 180);
      _smartShuffleController.recordPlaybackFeedback(
        current,
        listenedSeconds: pos.inSeconds,
        totalSeconds: dur.inSeconds,
      );
      NextTrackStrategyFactory.recordSkip(current, listenedSeconds: pos.inSeconds);
    }
    await _queueHandler.skipToQueueItem(
      targetTrack,
      fromUserQueue: fromUserQueue,
      fromPlayedHistory: fromPlayedHistory,
    );
  }

  Future<void> _skipToPreviousImpl({bool forcePreviousTrack = false}) async {
    if (PartySyncCoordinator.role == PartyRole.joiner) {
      AppLogger.log('PlayerHandler', 'skipToPrevious ignored on joiner device in party mode');
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastSkipTimeMs < PaatuAudioHandler._skipDebounceMs) {
      AppLogger.log('PlayerHandler', 'skipToPrevious ignored due to 300ms debounce lock');
      return;
    }
    _lastSkipTimeMs = now;

    await _queueHandler.skipToPrevious(forcePreviousTrack: forcePreviousTrack);
  }
}
