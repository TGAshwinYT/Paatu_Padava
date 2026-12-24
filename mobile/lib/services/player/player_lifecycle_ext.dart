part of '../audio/player_handler.dart';

extension PlayerLifecycleExt on PaatuAudioHandler {
  void _syncWidgetStateImpl({Song? song, bool? isPlaying}) {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final active = song ?? currentSong;
        final playing = isPlaying ?? _player.playing;
        PaatuAudioHandler._widgetChannel.invokeMethod('updateWidget', {
          'title': active?.title ?? 'Paatu Padava',
          'artist': active?.artist ?? 'Tap to play',
          'isPlaying': playing,
          'coverUrl': active?.localCoverPath ?? active?.coverUrl ?? '',
        }).catchError((_) {});
      } catch (e) {
        AppLogger.debug('PlayerHandler', 'Handled exception: $e');
      }
    }
  }

  void _didChangeAppLifecycleStateImpl(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _isAppTaskRemoved = false;
    }
    final inBackground = state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden;
    if (_isAppInBackground != inBackground) {
      _isAppInBackground = inBackground;
      AppLogger.log(
        'PaatuAudioHandler',
        'Lifecycle state: $state. Background position stream throttling active: $inBackground',
      );
    }
  }

  /// Single centralized position dispatcher fanning out to metrics and stream listeners
  void _onPositionTickImpl(Duration pos) {
    final engine = _queueHandler.crossfadeEngine;
    final useStandbyTimeline =
        engine.isCrossfading && engine.isSwapCommitted;
    final effectivePlayer =
        useStandbyTimeline ? (_playerFacade.standbyPlayer ?? _player) : _player;
    final effectivePos = useStandbyTimeline
        ? (_playerFacade.standbyPlayer?.position ?? Duration.zero)
        : pos;

    // 1. Telemetry / Scrobble milestone (15s minimum listen, threshold reached)
    final posSec = effectivePos.inSeconds;
    if (!_hasRecordedListen && posSec >= 15 && currentSong != null) {
      _hasRecordedListen = true;
    }

    if (!_hasRecordedHistory && currentSong != null) {
      final song = currentSong!;
      final totalSec = effectivePlayer.duration?.inSeconds ?? song.duration;
      final thresholdSec =
          (totalSec > 0 && totalSec < 60) ? (totalSec * 0.5) : 30.0;
      if (posSec >= thresholdSec) {
        _hasRecordedHistory = true;
        final track = TrackEntity.fromSong(song);
        HistoryManager.addToHistory(track);
        QueueCooldownManager.recordPlayed(song);
        AppLogger.log('PlayerHandler',
            'Scrobble milestone reached: Recorded play to HistoryManager and QueueCooldownManager for "${song.title}".');
      }
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final isPlaying = effectivePlayer.playing;

    // 2. High-precision lyrics fan-out (~50ms interval / 20 Hz)
    if (_lyricsPositionController != null &&
        _lyricsPositionController!.hasListener) {
      if (now - _lastLyricsEmitMs >= 50 || !isPlaying) {
        _lastLyricsEmitMs = now;
        _lyricsPositionController!.add(effectivePos);
      }
    }

    // 3. Throttled UI position fan-out (100ms foreground / 1500ms background)
    if (_throttledPositionController != null &&
        _throttledPositionController!.hasListener) {
      final intervalMs = _isAppInBackground ? 1500 : 100;
      if (now - _lastThrottledEmitMs >= intervalMs || !isPlaying) {
        _lastThrottledEmitMs = now;
        _throttledPositionController!.add(effectivePos);
      }
    }

    if (isPlaying && now - _lastSessionPersistMs >= 10000) {
      _lastSessionPersistMs = now;
      _queueHandler.persistCurrentSession();
    }
  }

  Future<void> _initAudioSessionImpl() async {
    if (!DesktopAudioAdapter.supportsAudioSession) return;
    try {
      final session = await AudioSession.instance;
      await session.configure(
        AudioSessionConfiguration(
          avAudioSessionCategory: AVAudioSessionCategory.playback,
          avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.allowBluetoothA2dp |
              AVAudioSessionCategoryOptions.allowAirPlay,
          avAudioSessionMode: AVAudioSessionMode.defaultMode,
          androidAudioAttributes: const AndroidAudioAttributes(
            contentType: AndroidAudioContentType.music,
            usage: AndroidAudioUsage.media,
          ),
          androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
          androidWillPauseWhenDucked: false,
        ),
      );
      _becomingNoisySub = session.becomingNoisyEventStream.listen((_) async {
        AppLogger.log('PlayerHandler', 'ACTION_AUDIO_BECOMING_NOISY (headset/BT unplugged) -> auto-pausing immediately');
        _resumeOnInterruptionEnd = false;
        await pause();
      });

      _interruptionSub = session.interruptionEventStream.listen((event) async {
        AppLogger.log('PlayerHandler', 'Audio interruption event: begin=${event.begin}, type=${event.type}');
        if (event.begin) {
          switch (event.type) {
            case AudioInterruptionType.duck:
              _queueHandler.isDuckingOrFadingVolume = true;
              final baseVolume = _queueHandler.getEffectiveVolumeForSong(currentSong);
              await _fadeVolumeTo((baseVolume * 0.22).clamp(0.0, 1.0), duration: const Duration(milliseconds: 180));
              break;
            case AudioInterruptionType.pause:
            case AudioInterruptionType.unknown:
              _resumeOnInterruptionEnd = _player.playing;
              await pause();
              break;
          }
        } else {
          switch (event.type) {
            case AudioInterruptionType.duck:
              final restoreVolume = _queueHandler.getEffectiveVolumeForSong(currentSong);
              await _fadeVolumeTo(restoreVolume, duration: const Duration(milliseconds: 320));
              _queueHandler.isDuckingOrFadingVolume = false;
              break;
            case AudioInterruptionType.pause:
            case AudioInterruptionType.unknown:
              if (_resumeOnInterruptionEnd) {
                _resumeOnInterruptionEnd = false;
                try {
                  final activeSession = await AudioSession.instance;
                  await activeSession.setActive(true);
                } catch (e) {
                  AppLogger.debug('PaatuAudioHandler', 'Could not reactivate AudioSession after interruption: $e');
                }
                await play();
              }
              break;
          }
        }
      });
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'AudioSession setup');
    }
  }

  void _updateCachedFavImpl() {
    final active = currentSong;
    if (active != null) {
      _cachedIsFav = FavoritesManager.isFavorite(active.id);
      _cachedFavSongId = active.id;
    } else {
      _cachedIsFav = false;
      _cachedFavSongId = null;
    }
  }

  Future<void> _fadeVolumeTo(
    double targetVolume, {
    Duration duration = const Duration(milliseconds: 220),
    int steps = 8,
  }) async {
    _duckFadeTimer?.cancel();
    final token = ++_duckFadeToken;
    final clampedTarget = targetVolume.clamp(0.0, 1.0);
    final startVolume = _player.volume.clamp(0.0, 1.0);
    if (steps <= 1 || (startVolume - clampedTarget).abs() < 0.01) {
      try {
        await _player.setVolume(clampedTarget);
      } catch (e) {
        AppLogger.debug('PlayerHandler', 'Volume fade skipped: $e');
      }
      return;
    }

    final stepMs = (duration.inMilliseconds / steps).round().clamp(16, 100);
    final completer = Completer<void>();
    int currentStep = 0;

    _duckFadeTimer = Timer.periodic(Duration(milliseconds: stepMs), (timer) async {
      if (token != _duckFadeToken) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete();
        return;
      }
      currentStep++;
      final t = (currentStep / steps).clamp(0.0, 1.0);
      final nextVolume = (startVolume + (clampedTarget - startVolume) * t).clamp(0.0, 1.0);
      try {
        await _player.setVolume(nextVolume);
      } catch (e) {
        AppLogger.debug('PlayerHandler', 'Volume fade step error: $e');
        timer.cancel();
        if (!completer.isCompleted) completer.complete();
        return;
      }
      if (currentStep >= steps) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete();
      }
    });

    await completer.future;
  }

  Future<void> _disposeImpl() async {
    _duckFadeToken++;
    _duckFadeTimer?.cancel();
    _lyricsDebounceTimer?.cancel();
    _becomingNoisySub?.cancel();
    _interruptionSub?.cancel();
    _playerStateSub?.cancel();
    _playbackEventSub?.cancel();
    _durationSub?.cancel();
    _positionHubSub?.cancel();
    _throttledPositionController?.close();
    _lyricsPositionController?.close();
    _smartShuffleController.dispose();
    _queueHandler.dispose();
  }
}
