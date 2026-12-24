part of '../audio_queue_handler.dart';

extension AudioQueueHandlerErrorRecovery on AudioQueueHandler {
  /// Centralized playback error recovery & diagnostic logger (Bloomee model).
  /// Single entry point for all playback errors (both setAudioSource failures and playbackEventStream runtime errors).
  /// Captures underlying ExoPlayer HTTP status (403, 416, SSL, Cleartext) and attempts Saavn fallback recovery ONCE.
  Future<void> handlePlaybackError(dynamic error, StackTrace? stackTrace, {required String context}) async {
    final current = currentSong;
    if (current == null || _isDisposed) return;

    if (_isRecovering) {
      AppLogger.log('AudioQueueHandler', '[$context] Recovery already in progress for "${current.title}", ignoring duplicate error');
      return;
    }

    // 1. Ignore abort / connection aborted errors (superseded by newer load or seek)
    final errorStr = error.toString().toLowerCase();
    final isAbort = errorStr.contains('abort') ||
        (error is PlatformException &&
            (error.code.toLowerCase() == 'abort' ||
                (error.message != null && error.message!.toLowerCase().contains('abort'))));
    if (isAbort) {
      AppLogger.log('AudioQueueHandler', '[$context] Ignoring aborted load (superseded by newer load): $error');
      return;
    }

    // 2. Attribute errors by playlist slot index:
    // If the error carries {index: 1} or non-playing index, drop the failing preloaded source ONLY.
    // Never blame, reload, or disrupt the healthy playing track!
    int? errorIndex;
    if (error is PlatformException && error.details is Map) {
      final idx = (error.details as Map)['index'];
      if (idx is int) {
        errorIndex = idx;
      }
    }
    if (errorIndex == null) {
      final match = RegExp(r'\{index:\s*(\d+)\}').firstMatch(error.toString());
      if (match != null) {
        errorIndex = int.tryParse(match.group(1)!);
      }
    }

    int? getSafeCurrentIndex() {
      try {
        return player.currentIndex;
      } catch (_) {
        return null;
      }
    }

    final currentPlayingIndex = getSafeCurrentIndex() ?? 0;
    if (errorIndex != null && errorIndex != currentPlayingIndex) {
      AppLogger.log(
        'AudioQueueHandler',
        '[$context] Playback error on non-playing preloaded slot $errorIndex (active playing index is $currentPlayingIndex). Dropping preloaded source without disrupting active playback.',
      );
      if (errorIndex < _playlistSource.length) {
        try {
          await _playlistSource.removeAt(errorIndex);
        } catch (e) {
          AppLogger.log('AudioQueueHandler', 'Safe catch removing preloaded error source: $e');
        }
      }
      final next = nextTrack;
      if (next != null) {
        streamResolver.invalidate(next.id);
        _updateTrackStreamUrl(next.id, '');
      }
      return;
    }

    final token = _sessionToken;
    _isRecovering = true;
    Duration savedPosition = Duration.zero;
    try {
      savedPosition = player.position;
    } catch (e) {
      AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
    }
    final resumePosition =
        savedPosition > const Duration(seconds: 2) ? savedPosition : Duration.zero;

    try {
      // 1. Capture and log the real underlying error
      final diagnostic = await AudioQueueHandler.diagnosePlaybackError(current, error, stackTrace);
      if (token != _sessionToken || _isDisposed) {
        AppLogger.log('AudioQueueHandler', '[$context] Stale error: session token changed during diagnosis, aborting recovery');
        return;
      }
      final failingUrl = current.streamUrl;
      final failingUri = failingUrl != null ? Uri.tryParse(failingUrl) : null;
      final failingMeta = failingUri != null
          ? 'host=${failingUri.host} c=${failingUri.queryParameters['c'] ?? '-'} expire=${failingUri.queryParameters['expire'] ?? '-'}'
          : 'host=none';
      AppLogger.log('ExoPlayerDiagnostic', '[$context] Real Error for "${current.title}" (${current.id}) [${current.source}] ($failingMeta): $diagnostic', level: LogLevel.warn);
      final isSaavnCdn = current.source == 'saavn' ||
          current.source == 'jiosaavn' ||
          (failingUrl != null && failingUrl.contains('saavncdn.com'));

      // Invalidate resolver cache, stale mapping (sync tombstone), YouTubeClient cache, and temp file
      streamResolver.invalidate(current.id);
      StreamCacheStore.deleteResolvedMapping(current.id);
      final ytId = YouTubeClient.extractVideoId(current.id) ?? current.id;
      YouTubeClient.invalidateStream(ytId, failedUrl: failingUrl);
      if (!DownloadManager.isDownloaded(current.id)) {
        try {
          final tempDir = await getTemporaryDirectory();
          final sanitizedId = current.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
          final corruptCache = File('${tempDir.path}/audio_$sanitizedId.mp4');
          if (corruptCache.existsSync()) {
            await corruptCache.delete();
            AppLogger.log('AudioQueueHandler', 'Deleted potentially corrupt temp cache file for "${current.title}"');
          }
        } catch (e) {
          AppLogger.debug('AudioQueueHandler', 'Corrupt temp cache cleanup notice: $e');
        }
      }
      if (!isSaavnCdn && failingUrl != null) {
        final failedClient = Uri.tryParse(failingUrl)?.queryParameters['c'];
        if (failedClient != null && failedClient.isNotEmpty) {
          DynamicScraperConfigService.reportClientFailure(
            failedClient,
            'Playback error: $diagnostic',
          );
        }
      }
      current.streamUrl = null;

      // 2. Retry handling with Bitrate Fallback + Cross-Provider Fallback
      if (!_hasRetriedCurrentTrack && !_isDisposed && token == _sessionToken) {
        _hasRetriedCurrentTrack = true;

        // STEP 2A: If a Saavn stream failed (e.g. 320kbps 404/403 on CDN), try Bitrate Fallback (160kbps, then 96kbps)
        if (isSaavnCdn && failingUrl != null) {
          final fallbackUrl = SaavnBitrateHelper.getNextFallbackUrl(failingUrl);
          if (fallbackUrl != null && !_isDisposed && token == _sessionToken) {
            AppLogger.log('AudioQueueHandler', 'Saavn bitrate fallback for "${current.title}": switching to lower bitrate $fallbackUrl');
            current.streamUrl = fallbackUrl;
            _updateTrackStreamUrl(current.id, fallbackUrl, source: 'saavn');
            final fallbackSource = await _buildAudioSource(current, allowNetworkResolve: false, preserveBitrate: true);
            if (token != _sessionToken || _isDisposed) return;
            if (fallbackSource != null) {
              try {
                _playlistSource = ConcatenatingAudioSource(
                  children: [fallbackSource],
                  useLazyPreparation: true,
                );
                await player.setAudioSource(
                  _playlistSource,
                  initialPosition: resumePosition,
                );
                if (token != _sessionToken || _isDisposed) return;
                await _ensureAudioSessionActive();
                if (token != _sessionToken || _isDisposed) return;
                // Do not await player.play(): just_audio's play() Future completes on pause/completion.
                unawaited(player.play().catchError((Object e, StackTrace st) {
                  AppLogger.recordError(e, st, context: 'saavn bitrate fallback play');
                  if (token == _sessionToken && !_isDisposed) {
                    final playErr = ErrorHandler.resolve(e, stackTrace: st, context: 'Playback error on ${current.title}');
                    errorNotifier.value = playErr;
                    onError?.call(playErr);
                  }
                }));
                if (token != _sessionToken || _isDisposed) return;
                final targetNorm = getEffectiveVolumeForSong(current);
                await player.setVolume(targetNorm);
                _startVolumeWatchdog(current);
                _consecutivePlaybackErrors = 0;
                preloadUpcomingTracks();
                AppLogger.log('AudioQueueHandler', 'Saavn bitrate fallback successful: "${current.title}" playing at reduced bitrate');
                return;
              } catch (bitrateErr, bitrateStack) {
                final bDiag = await AudioQueueHandler.diagnosePlaybackError(current, bitrateErr, bitrateStack);
                AppLogger.log('ExoPlayerDiagnostic', 'Saavn bitrate fallback failed for "${current.title}": $bDiag');
              }
            }
          }
        }

        if (token != _sessionToken || _isDisposed) return;

        // STEP 2B: Same-provider fresh re-resolution (with client rotation for YouTube), then cross-source fallback
        final failedClientTag =
            failingUri?.host.toLowerCase().contains('googlevideo.com') == true
                ? failingUri?.queryParameters['c']?.toUpperCase()
                : null;
        for (int attempt = 1; attempt <= 3; attempt++) {
          if (token != _sessionToken || _isDisposed) return;
          AppLogger.log('AudioQueueHandler', 'Recovery attempt $attempt/3 for "${current.title}"');
          current.streamUrl = null;
          String? freshUrl;
          String? usedAltId;
          try {
            freshUrl = await streamResolver.resolve(
              current,
              forceYouTubeFallback: !isSaavnCdn,
            );
            if (!isSaavnCdn &&
                freshUrl != null &&
                shouldRejectSameClientRetry(failingUrl, freshUrl)) {
              AppLogger.log(
                'AudioQueueHandler',
                'YouTube retry returned same failing client c=$failedClientTag; invalidating and rotating',
              );
              YouTubeClient.invalidateStream(ytId, failedUrl: freshUrl);
              freshUrl = null;
            }
          } catch (e) {
            AppLogger.log('AudioQueueHandler', 'Same-provider re-resolve threw for "${current.title}": $e');
          }
          if (freshUrl == null || freshUrl.isEmpty || freshUrl == failingUrl) {
            AppLogger.log('AudioQueueHandler', 'Same-provider re-resolve failed/unchanged; clearing stale mapping and trying cross-source fallback for "${current.title}"');
            StreamCacheStore.deleteResolvedMapping(current.id);
            freshUrl = await streamResolver.resolve(
              current,
              forceSaavnFallback: !isSaavnCdn,
              forceYouTubeFallback: isSaavnCdn,
            );
          }
          if ((freshUrl == null || freshUrl.isEmpty || freshUrl == failingUrl) &&
              !isSaavnCdn &&
              ytId.length == 11 &&
              streamResolver is DefaultStreamResolver) {
            try {
              final altId = await (streamResolver as DefaultStreamResolver)
                  .findAlternateYouTubeVideoId(current, failedVideoId: ytId);
              if (altId != null && altId.isNotEmpty) {
                AppLogger.log('AudioQueueHandler',
                    'Trying verified alternate YouTube upload $altId for "${current.title}" (display metadata preserved)');
                final altUrl = await YouTubeClient.getStreamUrl(
                  altId,
                  title: current.title,
                  artist: current.artist,
                );
                if (altUrl != null && altUrl.isNotEmpty && altUrl != failingUrl) {
                  freshUrl = altUrl;
                  usedAltId = altId;
                }
              }
            } catch (e) {
              AppLogger.debug('AudioQueueHandler', 'Alternate YouTube upload lookup notice: $e');
            }
          }
          if (token != _sessionToken || _isDisposed) return;
          if (freshUrl != null && freshUrl.isNotEmpty) {
            final resolvedSource = freshUrl.contains('saavncdn.com') ? 'saavn' : 'youtube';
            current.streamUrl = freshUrl;
            current.source = resolvedSource;
            _updateTrackStreamUrl(current.id, freshUrl, source: resolvedSource);

            final freshSource = await _buildAudioSource(
              current,
              allowNetworkResolve: false,
              preserveBitrate: true,
              bypassLocalCache: true,
            );
            if (token != _sessionToken || _isDisposed) return;
            if (freshSource != null) {
              try {
                _playlistSource = ConcatenatingAudioSource(
                  children: [freshSource],
                  useLazyPreparation: true,
                );
                await player.setAudioSource(
                  _playlistSource,
                  initialPosition: resumePosition,
                );
                if (token != _sessionToken || _isDisposed) return;
                await _ensureAudioSessionActive();
                if (token != _sessionToken || _isDisposed) return;
                // Do not await player.play(): just_audio's play() Future completes on pause/completion.
                unawaited(player.play().catchError((Object e, StackTrace st) {
                  AppLogger.recordError(e, st, context: 'fallback recovery play');
                  if (token == _sessionToken && !_isDisposed) {
                    final playErr = ErrorHandler.resolve(e, stackTrace: st, context: 'Playback error on ${current.title}');
                    errorNotifier.value = playErr;
                    onError?.call(playErr);
                  }
                }));
                if (token != _sessionToken || _isDisposed) return;
                final targetNorm = getEffectiveVolumeForSong(current);
                await player.setVolume(targetNorm);
                _startVolumeWatchdog(current);
                if (usedAltId != null) {
                  DefaultStreamResolver.saveResolvedMapping(
                      current.id, 'youtube:$usedAltId');
                }
                _consecutivePlaybackErrors = 0;
                preloadUpcomingTracks();
                AppLogger.log('AudioQueueHandler', 'Fallback recovery successful on attempt $attempt/3: "${current.title}" now playing via $resolvedSource');
                return;
              } catch (recoveryErr, recoveryStack) {
                final recDiag = await AudioQueueHandler.diagnosePlaybackError(current, recoveryErr, recoveryStack);
                AppLogger.log('ExoPlayerDiagnostic', 'Fallback play attempt $attempt/3 failed for "${current.title}": $recDiag', level: LogLevel.warn);
              }
            }
            // Invalidate the failing URL so the next retry attempt does not reuse it.
            streamResolver.invalidate(current.id);
            YouTubeClient.invalidateStream(ytId, failedUrl: freshUrl);
            if (usedAltId != null) {
              YouTubeClient.invalidateStream(usedAltId, failedUrl: freshUrl);
            }
            current.streamUrl = null;
          }
        }
      }

      if (token != _sessionToken || _isDisposed) {
        AppLogger.log('AudioQueueHandler', '[$context] Stale error: user transitioned or token expired, bypassing circuit breaker increment');
        return;
      }

      // 3. If fallback failed or track was already retried once:
      _consecutivePlaybackErrors++;
      if (_consecutivePlaybackErrors >= AudioQueueHandler._maxConsecutivePlaybackErrors) {
        AppLogger.log('AudioQueueHandler', 'Circuit breaker tripped: $_consecutivePlaybackErrors consecutive playback failures. Halting auto-skip storm.');
        _consecutivePlaybackErrors = 0;
        await player.stop();
        final haltErr = AppError(
          category: AppErrorCategory.unknown,
          userMessage: 'Playback paused after multiple track errors. Please check your connection or choose another song.',
          errorCode: 'ERR_PLAYBACK_LOOP_HALTED',
          actionLabel: 'Dismiss',
          actionType: AppActionType.none,
        );
        errorNotifier.value = haltErr;
        onError?.call(haltErr);
        if (isAudioHandlerInitialized) {
          audioHandler.playbackErrorNotifier.value = haltErr;
        }
        return;
      }

      final isNetworkFault = !ConnectivityService.currentIsOnline || ConnectivityService.isNetworkError(error);
      if (isNetworkFault && _currentTrack != null && !DownloadManager.isDownloaded(_currentTrack!.id)) {
        _wasStalledByNetwork = true;
        if (player.position > Duration.zero) {
          _networkStallOffset = player.position;
        }
        ConnectivityService.reportTransportFailure(error);
        _consecutivePlaybackErrors = 0; // Prevent network dropouts from tripping circuit breaker
        AppLogger.log('AudioQueueHandler', 'Network offline during playback error. Cached stall offset ${_networkStallOffset.inSeconds}s for automatic zero-touch recovery.');
      }

      final appErr = ErrorHandler.resolve(error, stackTrace: stackTrace, context: 'Playback error on ${current.title}');
      errorNotifier.value = appErr;
      onError?.call(appErr);
      if (isAudioHandlerInitialized) {
        audioHandler.playbackErrorNotifier.value = appErr;
      }

      // If stalled by network, HOLD position rather than auto-skipping and tripping circuit breaker
      if (_wasStalledByNetwork) {
        AppLogger.log('AudioQueueHandler', 'Holding playback on network-stalled track "${current.title}". Awaiting connection recovery...');
        try {
          player.pause();
        } catch (e) {
          AppLogger.debug('AudioQueueHandler', 'Handled exception: $e');
        }
        return;
      }

      if (hasNext && !_isDisposed && token == _sessionToken) {
        AppLogger.log('AudioQueueHandler', 'Advancing to next track after failure on "${current.title}"');
        Future.delayed(const Duration(milliseconds: 600), () {
          if (!_isDisposed && queue.isNotEmpty && _sessionToken == token) skipToNext(isUserInitiated: false);
        });
      }
    } finally {
      _isRecovering = false;
    }
  }

  /// Returns true when [candidateUrl] is identical to [failingUrl] or shares the
  /// same `googlevideo.com` client tag (`c=`), preventing a retry loop on the same broken client.
  static bool shouldRejectSameClientRetry(String? failingUrl, String? candidateUrl) {
    if (failingUrl == null || candidateUrl == null || candidateUrl.isEmpty) {
      return false;
    }
    if (candidateUrl == failingUrl) return true;
    final failUri = Uri.tryParse(failingUrl);
    final candUri = Uri.tryParse(candidateUrl);
    if (failUri == null || candUri == null) return false;
    if (!failUri.host.toLowerCase().contains('googlevideo.com') ||
        !candUri.host.toLowerCase().contains('googlevideo.com')) {
      return false;
    }
    final failC = failUri.queryParameters['c']?.toUpperCase() ?? '';
    final candC = candUri.queryParameters['c']?.toUpperCase() ?? '';
    return failC.isNotEmpty && failC == candC;
  }
}
