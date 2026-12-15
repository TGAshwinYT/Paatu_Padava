part of '../audio/player_handler.dart';

extension PlayerHandlerInitExt on PaatuAudioHandler {
  void _initHandlerImpl(AudioPlayer? player) {
    final initial = player ?? DesktopAudioAdapter.createPlayer();
    _playerFacade = ActivePlayerFacade(initialPlayer: initial);
    _queueHandler = AudioQueueHandler(
      player: initial,
      playerFacade: _playerFacade,
      onSongChanged: (song) => _onActiveTrackChanged(song),
      onPlayStateChanged: (_) => _broadcastState(),
      onQueueProgress: (idx, total) => _broadcastState(),
      onIdleRelease: () => _handleIdleRelease(),
    );

    _smartShuffleController = SmartShuffleController(queueHandler: _queueHandler);
    _queueTunerController = QueueTunerController(queueHandler: _queueHandler);

    // Keep legacy boolean notifier in sync with Smart mode
    _smartShuffleListener = () {
      isSmartShuffleNotifier.value = _smartShuffleController.isSmartActive;
    };
    _smartShuffleController.modeNotifier.addListener(_smartShuffleListener!);
    _initLyricsPreferenceSync();

    // Listen to favorite additions/removals to dynamically update notification heart action
    _favListener = () {
      _updateCachedFav();
      _broadcastState();
    };
    FavoritesManager.favoritesNotifier.addListener(_favListener!);

    // Synchronize host queue mutations to all connected party speakers
    _queueSyncListener = () {
      if (PartySyncCoordinator.isHost) {
        PartySyncCoordinator.notifyHostQueueUpdated(
          _queueHandler.queue,
          _queueHandler.currentIndex,
        );
      }
    };
    _queueHandler.queueNotifier.addListener(_queueSyncListener!);

    // Auto-skip if current song or artist is blacklisted by user
    _blacklistListener = () {
      final cur = currentSong;
      if (cur != null && BlacklistManager.isBlacklisted(cur)) {
        skipToNext();
      }
    };
    BlacklistManager.blacklistedSongsNotifier.addListener(_blacklistListener!);
    BlacklistManager.blacklistedArtistsNotifier.addListener(_blacklistListener!);

    // Connect 5-band equalizer directly to native audio session ID (Android-only)
    DesktopAudioAdapter.bindEqualizerFacade(_playerFacade);

    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (e) {
      AppLogger.debug('PaatuAudioHandler', 'Could not register WidgetsBinding observer: $e');
    }

    // Initialize Predictive Smart Cache for queue and radio streams
    SmartCacheService.instance.init();

    _audioSessionInitFuture = _initAudioSession();
    _initStreams();
  }
}
