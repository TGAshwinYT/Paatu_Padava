part of 'crossfade_engine.dart';

extension CrossfadeStandbyExt on CrossfadeEngine {
  Future<T> _withStandbyLock<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _standbyLockTail = _standbyLockTail.catchError((_) {}).then((_) async {
      try {
        final result = await action();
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

  /// Preloads [source] onto the lazy standby player (paused at volume 0.0).
  ///
  /// All standby player operations are serialized via [_withStandbyLock] so
  /// concurrent `setAudioSource`, `stop`, and `dispose` calls never collide
  /// on native ExoPlayer/MPV instances.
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

    await _withStandbyLock<void>(() async {
      try {
        if (attempt != _preloadAttemptToken ||
            _state == CrossfadeState.crossfading) {
          return;
        }
        final standby = facade!.getOrCreateStandby(standbyFactory!);
        if (standby == null) return;

        if (_preloadedSongId != null && _preloadedSongId != songId) {
          try {
            await standby.stop();
          } catch (e) {
            AppLogger.debug(
                'CrossfadeEngine', 'Standby pre-load stop notice: $e');
          }
          if (attempt != _preloadAttemptToken ||
              _state == CrossfadeState.crossfading) {
            return;
          }
        }

        _preloadedSongId = songId;
        _isPreloadedReady = false;
        final playlistSource = source is ConcatenatingAudioSource
            ? source
            : ConcatenatingAudioSource(
                children: [source],
                useLazyPreparation: true,
              );
        _standbyPlaylistSource = playlistSource;

        await standby.setVolume(0.0);
        await standby.setLoopMode(_activePlayer.loopMode);
        if (attempt != _preloadAttemptToken ||
            _state == CrossfadeState.crossfading) {
          return;
        }
        await standby.setAudioSource(playlistSource, preload: true);
        if (attempt != _preloadAttemptToken ||
            _state == CrossfadeState.crossfading) {
          return;
        }
        await standby.pause();
        if (attempt != _preloadAttemptToken ||
            _state == CrossfadeState.crossfading) {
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
        AppLogger.log('CrossfadeEngine',
            'Standby preload failed (will fallback to gapless): $e');
        await _disposeStandbyOnError();
      } finally {
        if (attempt == _preloadAttemptToken) {
          _inFlightPreloadSongId = null;
        }
      }
    });
  }

  /// Clears any preloaded standby track when the upcoming queue changes.
  Future<void> invalidateStandby() async {
    if (_state == CrossfadeState.crossfading) return;
    final attempt = ++_preloadAttemptToken;
    _inFlightPreloadSongId = null;
    _preloadedSongId = null;
    _isPreloadedReady = false;
    _standbyPlaylistSource = null;

    await _withStandbyLock<void>(() async {
      if (attempt != _preloadAttemptToken ||
          _state == CrossfadeState.crossfading) {
        return;
      }
      final standby = facade?.standbyPlayer;
      if (standby != null) {
        try {
          await standby.stop();
        } catch (e) {
          AppLogger.debug(
              'CrossfadeEngine', 'invalidateStandby stop notice: $e');
        }
      }
    });
  }

  Future<void> _disposeStandbyOnError() async {
    if (_state == CrossfadeState.crossfading) return;
    try {
      await facade?.disposeStandby();
    } catch (e) {
      AppLogger.debug(
          'CrossfadeEngine', 'disposeStandbyOnError notice: $e');
    }
  }
}
