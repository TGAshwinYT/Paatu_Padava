part of '../audio/player_handler.dart';

extension PlayerRecommendationsExt on PaatuAudioHandler {
  static const int _autoplayWindowSize = 5;
  static const int _autoplayLowWatermark = 3;
  static const int _autoplayPoolCapacity = 20;

  String _buildAutoplayPoolKey(Song seed) =>
      '${_queueTunerController.mode.name}_${SettingsManager.sameLanguageLock}';

  bool _isPoolCandidateEligible(Song candidate, Song seed) {
    if (candidate.isSameSongOrDub(seed)) return false;
    if (_queueHandler.queue.any((q) => q.isSameSongOrDub(candidate))) {
      return false;
    }
    if (QueueCooldownManager.isCoolingDown(candidate)) return false;
    if (SettingsManager.sameLanguageLock) {
      final targetLang = LanguageDetector.inferSongLanguage(seed);
      if (!LanguageDetector.isLanguageCompatible(candidate, targetLang)) {
        return false;
      }
    }
    return true;
  }

  List<Song> _popFromAutoplayPool(Song seed, int maxCount) {
    if (maxCount <= 0 || _autoplayPool.isEmpty) return const [];
    final picked = <Song>[];
    final remaining = <Song>[];
    for (final item in _autoplayPool) {
      if (!_isPoolCandidateEligible(item, seed)) {
        continue;
      }
      if (picked.length < maxCount) {
        picked.add(item);
      } else if (!picked.any((p) => p.isSameSongOrDub(item))) {
        remaining.add(item);
      }
    }
    _autoplayPool
      ..clear()
      ..addAll(remaining.take(_autoplayPoolCapacity));
    return picked;
  }

  /// Tops up the Up Next queue from the local [_autoplayPool] (1 track per
  /// advance when maintaining the 5-track window) and triggers a background
  /// batch refill only when the pool drops below [_autoplayLowWatermark].
  Future<void> topUpFromAutoplayPoolOrPrefetch(Song seedSong) async {
    final key = _buildAutoplayPoolKey(seedSong);
    if (_autoplayPoolKey != key) {
      clearAutoplayPool();
    }

    final remainingUpcoming =
        (_queueHandler.queue.length - 1 - _queueHandler.currentIndex)
            .clamp(0, _autoplayWindowSize);
    final needed = (_autoplayWindowSize - remainingUpcoming)
        .clamp(0, _autoplayWindowSize);

    if (needed > 0 && _autoplayPool.isNotEmpty && !_isForegroundDowngraded) {
      final fromPool = _popFromAutoplayPool(seedSong, needed);
      if (fromPool.isNotEmpty) {
        await _queueHandler.addAutoSuggestions(
          fromPool,
          autoAdvanceIfCompleted: true,
        );
        if (_queueHandler.hasNext) {
          await _queueHandler.preloadUpcomingTracks(_queueHandler.currentIndex);
        }
      }
    }

    if (_autoplayPool.length < _autoplayLowWatermark) {
      await prefetchNextRecommendations(seedSong);
    }
  }

  Future<int> addRadioMix({int count = 10}) async {
    final current = currentSong;
    if (current == null) return 0;
    final beforeCount = _queueHandler.queue.length;
    try {
      final strategy = NextTrackStrategyFactory.getStrategy(SettingsManager.nextTrackStrategy);
      final tracks = await strategy.getUpcomingTracks(
        seedSong: current,
        queue: _queueHandler.queue,
        history: HistoryManager.getHistory(),
        count: count,
      );
      if (tracks.isNotEmpty) {
        await _queueHandler.addAutoSuggestions(tracks);
      }
    } catch (e) {
      debugPrint('[PlayerHandler] addRadioMix error: $e');
    }
    return _queueHandler.queue.length - beforeCount;
  }

  Future<void> prefetchNextRecommendations(Song seedSong) async {
    if (_isPrefetchingRecommendations) return;
    _isPrefetchingRecommendations = true;
    final completer = Completer<void>();
    _inFlightPrefetchFuture = completer.future;
    final requestKey = _buildAutoplayPoolKey(seedSong);
    final requestEpoch = _autoplayPoolEpoch;
    try {
      final strategy = NextTrackStrategyFactory.getStrategy(SettingsManager.nextTrackStrategy);
      const count = 15;
      AppLogger.log('PlayerHandler', 'Prefetching next recommendations via ${strategy.displayName} for "${seedSong.title}"');

      unawaited(
        BackendRecommendationEnricher.enrich(
          seedSong: seedSong,
          existingSongs: [..._queueHandler.queue, ..._autoplayPool],
          isStillValid: () =>
              requestEpoch == _autoplayPoolEpoch &&
              _autoplayPoolKey == requestKey &&
              !_isForegroundDowngraded,
          onEnriched: (enriched) {
            final existing = [..._queueHandler.queue, ..._autoplayPool];
            for (final song in enriched) {
              if (_autoplayPool.length >= _autoplayPoolCapacity) break;
              if (!existing.any((e) => e.isSameSongOrDub(song))) {
                _autoplayPool.add(song);
              }
            }
          },
        ),
      );

      final rawTracks = await strategy.getUpcomingTracks(
        seedSong: seedSong,
        queue: _queueHandler.queue,
        history: HistoryManager.getHistory(),
        count: count,
      );
      if (requestEpoch != _autoplayPoolEpoch) return;
      final ranked = await QueueTunerController.filterAndRankCandidates(
        seedSong: seedSong,
        candidates: rawTracks,
        mode: _queueTunerController.mode,
      );
      if (requestEpoch != _autoplayPoolEpoch) return;
      if (ranked.isNotEmpty && !_isForegroundDowngraded) {
        final remainingUpcoming =
            (_queueHandler.queue.length - 1 - _queueHandler.currentIndex)
                .clamp(0, _autoplayWindowSize);
        final needed = (_autoplayWindowSize - remainingUpcoming)
            .clamp(0, _autoplayWindowSize);
        final toAdd = ranked.take(needed).toList();
        final overflow = ranked.skip(needed).take(_autoplayPoolCapacity).toList();
        _autoplayPoolKey = requestKey;
        _autoplayPool
          ..clear()
          ..addAll(overflow);
        if (toAdd.isNotEmpty) {
          await _queueHandler.addAutoSuggestions(toAdd, autoAdvanceIfCompleted: true);
          if (_queueHandler.hasNext) {
            await _queueHandler.preloadUpcomingTracks(_queueHandler.currentIndex);
          }
        }
      }
    } catch (e) {
      debugPrint('[PlayerHandler] prefetchNextRecommendations error: $e');
    } finally {
      _isPrefetchingRecommendations = false;
      if (!completer.isCompleted) completer.complete();
      _inFlightPrefetchFuture = null;
    }
  }

  Future<void> handleAutoplayQueueEnd(Song current) async {
    final seedId = current.id;
    final epoch = _autoplayPoolEpoch;
    bool isStillCurrent() => currentSong?.id == seedId && _autoplayPoolEpoch == epoch;
    try {
      if (_inFlightPrefetchFuture != null) {
        await _inFlightPrefetchFuture;
        if (!isStillCurrent()) return;
        if (_queueHandler.hasNext) {
          await _queueHandler.preloadUpcomingTracks(_queueHandler.currentIndex);
          if (!isStillCurrent()) return;
          await _queueHandler.skipToNext(isUserInitiated: false, bypassTransitionLock: true);
          return;
        }
      }

      if (_autoplayPoolKey == _buildAutoplayPoolKey(current) &&
          _autoplayPool.isNotEmpty) {
        final fromPool = _popFromAutoplayPool(current, _autoplayWindowSize);
        if (fromPool.isNotEmpty) {
          await _queueHandler.addAutoSuggestions(fromPool, autoAdvanceIfCompleted: false);
          if (!isStillCurrent()) return;
          if (_queueHandler.hasNext) {
            await _queueHandler.preloadUpcomingTracks(_queueHandler.currentIndex);
            if (!isStillCurrent()) return;
            await _queueHandler.skipToNext(isUserInitiated: false, bypassTransitionLock: true);
            return;
          }
        }
      }

      final strategy = NextTrackStrategyFactory.getStrategy(SettingsManager.nextTrackStrategy);
      var tracks = await strategy.getUpcomingTracks(
        seedSong: current,
        queue: _queueHandler.queue,
        history: HistoryManager.getHistory(),
        count: 6,
        allowLocalFallback: false,
      );
      if (!isStillCurrent()) return;

      if (tracks.isEmpty) {
        final radioTracks = await RadioEngine.buildSongRadio(current);
        if (!isStillCurrent()) return;
        tracks = radioTracks.where((s) => s.id != current.id).toList();
      }

      final String? lockedLang = SettingsManager.sameLanguageLock
          ? LanguageDetector.inferSongLanguage(current)
          : null;

      if (tracks.isEmpty) {
        final q = current.artist.trim().isNotEmpty ? '${current.artist} ${current.title}' : current.title;
        try {
          final saavn = await SaavnClient.search(q, limit: 6, language: lockedLang);
          tracks = saavn
              .where((s) =>
                  s.id != current.id &&
                  (lockedLang == null ||
                      LanguageDetector.isLanguageCompatible(s, lockedLang)))
              .toList();
        } catch (e) {
          AppLogger.debug('PlayerRecommendationsExt', 'Saavn fallback search failed: $e');
        }
      }

      if (tracks.isEmpty) {
        final q = current.artist.trim().isNotEmpty ? '${current.artist} ${current.title}' : current.title;
        try {
          final yt = await YouTubeClient.search(q, limit: 6);
          tracks = yt
              .where((s) =>
                  s.id != current.id &&
                  (lockedLang == null ||
                      LanguageDetector.isLanguageCompatible(s, lockedLang)))
              .toList();
        } catch (e) {
          AppLogger.debug('PlayerRecommendationsExt', 'YouTube fallback search failed: $e');
        }
      }

      if (tracks.isEmpty) {
        tracks = await strategy.getUpcomingTracks(
          seedSong: current,
          queue: _queueHandler.queue,
          history: HistoryManager.getHistory(),
          count: 6,
          allowLocalFallback: true,
        );
      }

      if (tracks.isNotEmpty) {
        if (_queueHandler.currentSong?.id != current.id) {
          AppLogger.log('PlayerHandler', 'handleAutoplayQueueEnd aborted: active song changed from "${current.title}"');
          return;
        }
        final toAdd = tracks.take(_autoplayWindowSize).toList();
        await _queueHandler.addAutoSuggestions(toAdd, autoAdvanceIfCompleted: false);
        if (_queueHandler.hasNext) {
          await _queueHandler.preloadUpcomingTracks(_queueHandler.currentIndex);
          await _queueHandler.skipToNext(isUserInitiated: false, bypassTransitionLock: true);
          return;
        }
      }
    } catch (e) {
      debugPrint('[PlayerHandler] handleAutoplayQueueEnd error: $e');
    }
    _queueHandler.startIdleTimer();
  }

  Future<int> startSongRadio(Song seedSong) async {
    try {
      final strategy = NextTrackStrategyFactory.getStrategy(SettingsManager.nextTrackStrategy);
      strategy.resetSession(initialAnchor: seedSong);
      final tracks = await strategy.getUpcomingTracks(
        seedSong: seedSong,
        queue: [seedSong],
        history: HistoryManager.historyNotifier.value.map((e) => e.toSong()).toList(),
        count: 25,
      );
      if (tracks.isNotEmpty) {
        final radioQueue = [seedSong, ...tracks];
        await playSong(seedSong, queue: radioQueue);
        return radioQueue.length;
      }
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'startSongRadio with ${SettingsManager.nextTrackStrategy.name}');
    }
    return 0;
  }
}
