part of '../audio_queue_handler.dart';

extension QueueLoaderExt on AudioQueueHandler {
  /// Hydrates a saved queue and active track in a paused state on startup
  /// without touching the network or resolving expiring stream URLs.
  void _restorePausedSessionImpl(
    List<Song> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
    bool shuffleEnabled = false,
    String repeatMode = 'off',
  }) {
    if (tracks.isEmpty || _isDisposed) return;
    final entities = tracks.map((t) => AudioQueueHandler._toEntity(t)).toList();
    final safeIdx = (initialIndex >= 0 && initialIndex < entities.length) ? initialIndex : 0;
    _contextQueue
      ..clear()
      ..addAll(entities);
    _contextShuffleIndices.clear();
    _isShuffleEnabled = shuffleEnabled;
    if (shuffleEnabled) {
      _contextShuffleIndices.addAll(List.generate(entities.length, (i) => i));
    }
    final loopMode = switch (repeatMode) {
      'one' => LoopMode.one,
      'all' => LoopMode.all,
      _ => LoopMode.off,
    };
    try {
      player.setLoopMode(loopMode == LoopMode.one ? LoopMode.one : LoopMode.off);
    } catch (e) {
      AppLogger.debug('QueueLoaderExt', 'setLoopMode($loopMode) failed during restore: $e');
    }
    _userQueue.clear();
    _playbackHistory.clear();
    _actuallyPlayedInSession.clear();
    _contextIndex = safeIdx;
    _currentTrack = entities[safeIdx];
    _currentTrackIsFromUserQueue = false;
    _pendingRestorePosition = initialPosition > Duration.zero ? initialPosition : null;
    _syncState();
    final activeSong = _currentTrack!.toSong();
    onSongChanged?.call(activeSong);
  }

  Future<void> _rampLoadVolume(double from, double to, int token) async {
    try {
      for (int i = 1; i <= 6; i++) {
        if (token != _sessionToken) return;
        await player.setVolume(from + (to - from) * (i / 6.0));
        await Future.delayed(const Duration(milliseconds: 28));
      }
    } catch (_) {}
  }

  Future<void> _loadQueueImpl(
    List<dynamic> tracks, {
    int initialIndex = 0,
    bool autoPlay = true,
    bool isPartyDriven = false,
    bool preserveUserQueue = false,
  }) async {
    if (tracks.isEmpty) {
      _isLoading = false;
      return;
    }

    final entities = tracks.map((t) => AudioQueueHandler._toEntity(t)).toList();
    final safeInitialIndex = (initialIndex >= 0 && initialIndex < entities.length) ? initialIndex : 0;
    final orderedTracks = entities;
    final targetTrack = orderedTracks[safeInitialIndex];

    if (_isLoading && _currentTrack?.id == targetTrack.id) {
      AppLogger.log('AudioQueueHandler', 'loadQueue: duplicate call for "${targetTrack.title}" ignored (already loading)');
      return;
    }

    cancelIdleTimer();
    final token = ++_sessionToken;
    _preloadToken++;
    _activeLoadSessionToken = token;
    _isLoading = true;
    isPartyDrivenLoad = isPartyDriven;

    try {
      AppLogger.log('AudioQueueHandler', 'loadQueue: ${orderedTracks.length} tracks (preserving order, initialIndex=$initialIndex), autoPlay=$autoPlay');

      try {
        await _crossfadeEngine.cancelCrossfade(snapActiveToFull: false);
      } catch (e) {
        AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
      }
      final didSoftFadeOut = autoPlay &&
          !isPartyDriven &&
          !PartySyncCoordinator.isActive &&
          player.playing &&
          SettingsManager.crossfadeSeconds > 0;
      if (didSoftFadeOut) {
        await _rampLoadVolume(player.volume.clamp(0.0, 1.0), 0.0, token);
        if (token != _sessionToken) return;
      }
      try {
        await player.stop();
      } catch (e) {
        AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
      }

      if (token != _sessionToken) return;

      final wasShuffled = _isShuffleEnabled;
      _contextQueue.clear();
      _contextQueue.addAll(orderedTracks);
      _contextShuffleIndices.clear();
      _isShuffleEnabled = false;

      if (!preserveUserQueue) {
        _userQueue.clear();
      }
      _playbackHistory.clear();
      _actuallyPlayedInSession.clear();
      _lastCompletedTrackId = null;
      _isAdvancing = false;
      _hasRetriedCurrentTrack = false;
      _hasEnforcedInitialVolume = false;
      _resetTrackMilestones();

      _contextIndex = safeInitialIndex;
      _currentTrack = orderedTracks[safeInitialIndex];
      if (wasShuffled && orderedTracks.length > 1) {
        _isShuffleEnabled = true;
        final indices = List<int>.generate(orderedTracks.length, (i) => i)
          ..remove(safeInitialIndex)
          ..shuffle();
        _contextShuffleIndices
          ..clear()
          ..add(safeInitialIndex)
          ..addAll(indices);
        _contextIndex = 0;
      }
      _lastCompletedSeedSong = _currentTrack?.toSong();
      _currentTrackIsFromUserQueue = false;

      NextTrackStrategyFactory.resetSession(initialAnchor: _currentTrack?.toSong());
      if (isAudioHandlerInitialized) {
        audioHandler.clearAutoplayPool();
      }

      final activeSong = _currentTrack!.toSong();
      final currentRequestId = ++_loadRequestId;
      if (activeSong.streamUrl == null || activeSong.streamUrl!.isEmpty || streamResolver.isExpired(activeSong.id)) {
        final resolvedUrl = await _resolveStreamUrl(activeSong);
        if (currentRequestId != _loadRequestId || token != _sessionToken) return;
        if (resolvedUrl != null && resolvedUrl.isNotEmpty) {
          activeSong.streamUrl = resolvedUrl;
          _updateTrackStreamUrl(activeSong.id, resolvedUrl);
        } else {
          AppLogger.log('AudioQueueHandler', 'Failed to resolve active song: "${activeSong.title}".');
          final appErr = AppError.songUnavailable(
            activeSong.title,
            debugDetails: 'Active song stream resolution returned null in loadQueue',
          );
          errorNotifier.value = appErr;
          onError?.call(appErr);
          if (isAudioHandlerInitialized && !hasNext) {
            audioHandler.playbackErrorNotifier.value = appErr;
          }
        }
      }

      final List<AudioSource> sources = [];
      final activeSrc = (activeSong.streamUrl != null && activeSong.streamUrl!.isNotEmpty)
          ? await _buildAudioSource(
              activeSong,
              allowNetworkResolve: true,
              bypassLocalCache: _hasRetriedCurrentTrack,
            )
          : null;

      if (currentRequestId != _loadRequestId || token != _sessionToken) return;
      if (activeSrc != null) {
        _syncState();
        if (!isPartyDrivenLoad) {
          onSongChanged?.call(activeSong);
          persistCurrentSession();
        }
        sources.add(activeSrc);
        if (!PartySyncCoordinator.isActive) {
          final next = nextTrack;
          if (next != null) {
            // Next track attaches only if cached/local; uncached loads in background.
            final nextSrc = await _buildAudioSource(next.toSong(), allowNetworkResolve: false);
            if (currentRequestId != _loadRequestId || token != _sessionToken) return;
            if (nextSrc != null) {
              sources.add(nextSrc);
            }
          }
        }
      } else {
        _syncState();
        if (!isPartyDrivenLoad) {
          onSongChanged?.call(activeSong);
          persistCurrentSession();
        }
        AppLogger.log('AudioQueueHandler', 'Active song "${activeSong.title}" could not be resolved.');
        _consecutivePlaybackErrors++;
        if (_consecutivePlaybackErrors >= AudioQueueHandler._maxConsecutivePlaybackErrors) {
          _consecutivePlaybackErrors = 0;
          await player.stop();
          final err = AppError(
            category: AppErrorCategory.songUnavailable,
            userMessage: 'Playback paused after multiple tracks failed to load.',
            actionLabel: 'Dismiss',
            actionType: AppActionType.none,
            errorCode: 'ERR_PLAYBACK_LOOP_HALTED',
          );
          errorNotifier.value = err;
          onError?.call(err);
          if (isAudioHandlerInitialized) {
            audioHandler.playbackErrorNotifier.value = err;
          }
          return;
        }
        if (autoPlay) {
          await player.pause();
          final err = AppError(
            category: AppErrorCategory.songUnavailable,
            userMessage: 'Unable to play "${activeSong.title}".',
            actionLabel: 'Dismiss',
            actionType: AppActionType.none,
            errorCode: 'ERR_SONG_UNAVAILABLE',
          );
          errorNotifier.value = err;
          onError?.call(err);
          if (isAudioHandlerInitialized) {
            audioHandler.playbackErrorNotifier.value = err;
          }
          return;
        }
      }

      if (sources.isEmpty) {
        _syncState();
        if (!isPartyDrivenLoad) {
          onSongChanged?.call(activeSong);
          persistCurrentSession();
        }
        AppLogger.log('AudioQueueHandler', 'No playable tracks found in audio source window.');
        return;
      }

      _playlistBaseIndex = currentIndex;
      _playlistSource = ConcatenatingAudioSource(
        children: sources,
        useLazyPreparation: true,
      );

      final targetNorm = getEffectiveVolumeForSong(activeSong);
      try {
        await player.setVolume(didSoftFadeOut ? 0.0 : targetNorm);
      } catch (e) {
        AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
      }

      try {
        await player.setAudioSource(
          _playlistSource,
          initialIndex: 0,
          initialPosition: Duration.zero,
        );
        if (token != _sessionToken) return;

        if (autoPlay) {
          await _ensureAudioSessionActive();
          player.play().catchError((e, st) {
            AppLogger.recordError(e, st, context: 'player.play in loadQueue');
          });
          if (didSoftFadeOut) {
            await _rampLoadVolume(0.0, targetNorm, token);
          } else {
            try { await player.setVolume(targetNorm); } catch (_) {}
          }
          _startVolumeWatchdog(activeSong);
        } else {
          try {
            if (player.processingState != ProcessingState.ready) {
              await player.processingStateStream
                  .firstWhere((state) => state == ProcessingState.ready || state == ProcessingState.idle)
                  .timeout(const Duration(seconds: 8));
            }
          } catch (e) {
            AppLogger.log('AudioQueueHandler', 'autoPlay=false wait for ready timed out or noticed: $e');
          }
        }

        _hasRetriedCurrentTrack = false;
        _hasDownscaledCurrentTrack = false;
        _cancelBufferStallWatchdog();
        onQueueProgress?.call(currentIndex, queue.length);
        _schedulePreload();
      } catch (e, stack) {
        final errStr = e.toString();
        if ((errStr.contains('Connection aborted') || errStr.contains('403')) &&
            token == _sessionToken) {
          DefaultStreamResolver.recordTrace(activeSong.id, 'setAudioSource failed ($errStr) -> invalidating & re-resolving');
          final failedUrl = activeSong.streamUrl;
          activeSong.streamUrl = null;
          streamResolver.invalidate(activeSong.id);
          StreamCacheStore.deleteResolvedMapping(activeSong.id);
          DefaultStreamResolver.invalidateStream(activeSong.id);
          YouTubeClient.invalidateStream(activeSong.id, failedUrl: failedUrl);
          await Future.delayed(const Duration(milliseconds: 250));
          if (token == _sessionToken) {
            try {
              final freshSrc = await _buildAudioSource(
                activeSong,
                allowNetworkResolve: true,
                bypassLocalCache: true,
              );
              if (freshSrc != null && token == _sessionToken) {
                _playlistSource = ConcatenatingAudioSource(
                  children: [freshSrc],
                  useLazyPreparation: true,
                );
                await player.setAudioSource(
                  _playlistSource,
                  initialIndex: 0,
                  initialPosition: Duration.zero,
                );
                if (token == _sessionToken && autoPlay) {
                  await player.setVolume(targetNorm);
                  await _ensureAudioSessionActive();
                  player.play().catchError((err, st) {
                    AppLogger.recordError(err, st, context: 'player.play retry in loadQueue');
                  });
                }
                return;
              }
            } catch (retryErr, retryStack) {
              try { await player.setVolume(targetNorm); } catch (_) {}
              DefaultStreamResolver.recordTrace(activeSong.id, 're-resolve retry failed: $retryErr');
              AppLogger.recordError(retryErr, retryStack, context: 'AudioQueueHandler.loadQueue setAudioSource retry');
              await handlePlaybackError(retryErr, retryStack, context: 'loadQueue');
              return;
            }
          }
        }
        try { await player.setVolume(targetNorm); } catch (_) {}
        DefaultStreamResolver.recordTrace(activeSong.id, 'setAudioSource fatal: $e');
        AppLogger.recordError(e, stack, context: 'AudioQueueHandler.loadQueue setAudioSource');
        await handlePlaybackError(e, stack, context: 'loadQueue');
      }
    } finally {
      _isPreparing = false;
      if (_activeLoadSessionToken == token) {
        _isLoading = false;
        isPartyDrivenLoad = false;
      }
    }
  }

  /// Prepares and plays the existing [_currentTrack] from an idle player without
  /// clearing playback history, user queue, or shuffle state.
  Future<void> prepareCurrentTrackAndPlay({Duration? resumePos}) async {
    final active = _currentTrack;
    if (active == null) return;
    await _playTrackEntity(active);
    if (resumePos != null && resumePos > Duration.zero) {
      await player.seek(resumePos);
    }
  }

  void restoreTrackFromFailure(TrackEntity prev) {
    _currentTrack = prev;
    _currentTrackIsFromUserQueue = prev.isUserEnqueued;
    if (!prev.isUserEnqueued) {
      var ctxIdx = _contextQueue.indexWhere((t) => identical(t, prev));
      if (ctxIdx == -1) ctxIdx = _contextQueue.indexWhere((t) => t.id == prev.id);
      if (ctxIdx != -1) {
        if (_isShuffleEnabled) {
          final shufIdx = _contextShuffleIndices.indexOf(ctxIdx);
          if (shufIdx != -1) {
            _contextIndex = shufIdx;
          }
        } else {
          _contextIndex = ctxIdx;
        }
      }
    }
    _syncState();
    onSongChanged?.call(prev.toSong());
  }

  /// Removes any preloaded next-track sources beyond the active item (e.g. when entering Party Mode).
  Future<void> clearPreloadedNextSources() async {
    _crossfadeEngine.reset();
    if (_playlistSource.length > 1) {
      await _playlistSource.removeRange(1, _playlistSource.length);
    }
  }
}
