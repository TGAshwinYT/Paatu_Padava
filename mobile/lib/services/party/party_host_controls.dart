part of 'party_sync_coordinator.dart';

/// Builds a compact windowed slice of up to [maxItems] tracks centered around
/// [currentIndex] so queue indices stay accurate past index 30 and UDP packets
/// stay below MTU limits.
({List<Map<String, dynamic>> items, int adjustedIndex}) _buildWindowedCompactQueue(
  List<Song> queue,
  int currentIndex, {
  String? activeSongId,
  int maxItems = 30,
}) {
  if (queue.isEmpty) return (items: const [], adjustedIndex: 0);
  final clampedIdx = currentIndex.clamp(0, queue.length - 1);
  final start = queue.length <= maxItems
      ? 0
      : (clampedIdx - 5).clamp(0, queue.length - maxItems);
  final end = (start + maxItems).clamp(0, queue.length);
  final items = queue.sublist(start, end).map((s) {
    final m = Map<String, dynamic>.from(s.toMap());
    m.remove('lyrics');
    m.remove('encryptedMediaUrl');
    if (s.id != activeSongId) {
      m.remove('streamUrl');
    }
    return m;
  }).toList();
  return (items: items, adjustedIndex: clampedIdx - start);
}

Future<void> _notifyHostPlayImpl(
  Song song, {
  int positionMs = 0,
  List<Song>? queue,
  int? currentIndex,
}) async {
  if (!PartySyncCoordinator.isHost) return;
  final now = DateTime.now().millisecondsSinceEpoch;
  PartySyncCoordinator._lastAnnouncedSongId = song.id;
  PartySyncCoordinator._lastAnnouncedTimeMs = now;
  PartySyncCoordinator._cancelPendingScheduledOperations();

  final cmdId = PartySyncCoordinator._uuid.v4();
  PartySyncCoordinator._pendingPrepareCmdId = cmdId;
  PartySyncCoordinator._ackedPeersForCmd.clear();
  final epoch = ++PartySyncCoordinator._sessionEpoch;
  final seq = ++PartySyncCoordinator._currentHostSeq;

  final directUrl = song.streamUrl ??
      DefaultStreamResolver.getCachedStream(song.id) ??
      audioHandler.currentSong?.streamUrl;

  final queueWindow = queue != null
      ? _buildWindowedCompactQueue(queue, currentIndex ?? 0, activeSongId: song.id)
      : null;

  final preparePayload = {
    'cmdId': cmdId,
    'epoch': epoch,
    'seq': seq,
    'song': song.toMap(),
    'songId': song.id,
    'streamUrl': directUrl,
    'positionMs': positionMs,
    'currentIndex': queueWindow?.adjustedIndex ?? 0,
    'queue': queueWindow?.items,
  };

  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'sync_prepare',
    preparePayload,
  );
  PartyLanAccelerator.sendSyncEvent('sync_prepare', preparePayload);

  final hasRemotePeers = PartySyncCoordinator._knownPeers.values.any((p) => !p.isSelf);
  if (hasRemotePeers) {
    PartySyncCoordinator._peerReadyCompleter = Completer<void>();
    final isLan = PartyLanAccelerator.isLanActiveNotifier.value;
    final barrierTimeoutMs = _lookaheadAckedSongIds.contains(song.id) ? 350 : (isLan ? 1200 : 3500);
    try {
      await PartySyncCoordinator._peerReadyCompleter!.future
          .timeout(Duration(milliseconds: barrierTimeoutMs));
    } catch (e) {
      AppLogger.debug('PartySyncCoordinator', 'Handled exception: $e');
    }
    PartySyncCoordinator._peerReadyCompleter = null;
  }

  if (PartySyncCoordinator._pendingPrepareCmdId != cmdId) {
    AppLogger.debug('PartySyncCoordinator',
        'Prepare cycle for $cmdId superseded; aborting stale play broadcast.');
    return;
  }
  PartySyncCoordinator._pendingPrepareCmdId = null;

  final peerRtts = PartySyncCoordinator._knownPeers.values
      .where((p) => !p.isSelf)
      .map((p) => p.rttMs)
      .toList();
  final isLan = PartyLanAccelerator.isLanActiveNotifier.value;
  final leadTimeMs = ScheduledPlaybackCalculator.calculateAdaptiveLeadTimeMs(
    peerRtts: peerRtts,
    isLan: isLan,
  );
  final hostNow = DateTime.now().millisecondsSinceEpoch;
  final startAtEpochMs = hostNow + leadTimeMs;

  final playPayload = {
    'cmdId': PartySyncCoordinator._uuid.v4(),
    'prepareCmdId': cmdId,
    'epoch': epoch,
    'seq': ++PartySyncCoordinator._currentHostSeq,
    'song': song.toMap(),
    'songId': song.id,
    'streamUrl': directUrl,
    'positionMs': positionMs,
    'referenceHostEpochMs': startAtEpochMs,
    'referencePositionMs': positionMs,
    'startAtEpochMs': startAtEpochMs,
    'currentIndex': queueWindow?.adjustedIndex ?? (currentIndex ?? 0),
    'isPlaying': true,
  };

  final playSeq = playPayload['seq'];
  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'sync_play',
    playPayload,
  );
  PartyLanAccelerator.sendSyncEvent('sync_play', playPayload);
  PartySyncCoordinator._pendingPlayResendTimer?.cancel();
  PartySyncCoordinator._pendingPlayResendTimer = Timer(const Duration(milliseconds: 30), () {
    PartySyncCoordinator._pendingPlayResendTimer = null;
    if (PartySyncCoordinator.isHost && PartySyncCoordinator._currentHostSeq == playSeq) {
      PartyLanAccelerator.sendSyncEvent('sync_play', playPayload);
    }
  });

  await audioHandler.player.pause();
  if (positionMs > 0) {
    await audioHandler.player.seek(Duration(milliseconds: positionMs));
  } else {
    await audioHandler.player.seek(Duration.zero);
  }

  final remainingDelay = startAtEpochMs - DateTime.now().millisecondsSinceEpoch;
  if (remainingDelay > 10) {
    PartySyncCoordinator._pendingScheduledPlayTimer?.cancel();
    PartySyncCoordinator._pendingScheduledPlayTimer = Timer(Duration(milliseconds: remainingDelay), () {
      if (PartySyncCoordinator.isHost) {
        _lastScheduledPlayActualEpochMs = DateTime.now().millisecondsSinceEpoch;
        audioHandler.player.play().catchError((e) {
          AppLogger.debug('PartySyncCoordinator', 'Host scheduled play error: $e');
        });
      }
    });
  } else {
    _lastScheduledPlayActualEpochMs = DateTime.now().millisecondsSinceEpoch;
    audioHandler.player.play().catchError((e) {
      AppLogger.debug('PartySyncCoordinator', 'Host immediate play error: $e');
    });
  }
}

Future<void> _notifyHostPauseImpl() async {
  if (!PartySyncCoordinator.isHost) return;
  final pos = audioHandler.player.position.inMilliseconds;
  final seq = ++PartySyncCoordinator._currentHostSeq;
  final payload = {
    'cmdId': PartySyncCoordinator._uuid.v4(),
    'seq': seq,
    'positionMs': pos,
  };

  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'sync_pause',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('sync_pause', payload);
}

Future<void> _notifyHostSeekImpl(Duration position) async {
  if (!PartySyncCoordinator.isHost) return;
  final seq = ++PartySyncCoordinator._currentHostSeq;
  final payload = {
    'cmdId': PartySyncCoordinator._uuid.v4(),
    'seq': seq,
    'positionMs': position.inMilliseconds,
  };

  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'sync_seek',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('sync_seek', payload);
}

Future<void> _notifyHostResumeImpl() async {
  if (!PartySyncCoordinator.isHost) return;
  final pos = audioHandler.player.position.inMilliseconds;
  final now = DateTime.now().millisecondsSinceEpoch;
  final curSong = audioHandler.currentSong;
  final seq = ++PartySyncCoordinator._currentHostSeq;

  final peerRtts = PartySyncCoordinator._knownPeers.values.where((p) => !p.isSelf).map((p) => p.rttMs).toList();
  final isLan = PartyLanAccelerator.isLanActiveNotifier.value;
  final leadTimeMs = ScheduledPlaybackCalculator.calculateAdaptiveLeadTimeMs(
    peerRtts: peerRtts,
    isLan: isLan,
  );
  final startAtEpochMs = now + leadTimeMs;

  final payload = {
    'cmdId': PartySyncCoordinator._uuid.v4(),
    'seq': seq,
    'song': curSong?.toMap(),
    'songId': curSong?.id,
    'positionMs': pos,
    'referenceHostEpochMs': startAtEpochMs,
    'referencePositionMs': pos,
    'startAtEpochMs': startAtEpochMs,
    'isPlaying': true,
  };

  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'sync_play',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('sync_play', {
    'cmdId': payload['cmdId'],
    'seq': seq,
    'songId': curSong?.id,
    'positionMs': pos,
    'referenceHostEpochMs': startAtEpochMs,
    'referencePositionMs': pos,
    'startAtEpochMs': startAtEpochMs,
    'isPlaying': true,
  });

  final remainingDelay = startAtEpochMs - DateTime.now().millisecondsSinceEpoch;
  if (remainingDelay > 10) {
    await audioHandler.player.pause();
    PartySyncCoordinator._pendingScheduledPlayTimer?.cancel();
    PartySyncCoordinator._pendingScheduledPlayTimer = Timer(Duration(milliseconds: remainingDelay), () {
      if (PartySyncCoordinator.isHost) {
        audioHandler.player.play().catchError((e) {
          AppLogger.debug('PartySyncCoordinator', 'Host resume error: $e');
        });
      }
    });
  } else {
    audioHandler.player.play().catchError((e) {
      AppLogger.debug('PartySyncCoordinator', 'Host resume error: $e');
    });
  }
}

void _broadcastCurrentStateImpl() {
  if (!PartySyncCoordinator.isHost) return;
  final pos = audioHandler.player.position.inMilliseconds;
  final now = DateTime.now().millisecondsSinceEpoch;
  final isPlaying = audioHandler.playbackState.value.playing;
  final currentSong = audioHandler.currentSong;

  final seq = ++PartySyncCoordinator._currentHostSeq;
  final directUrl = currentSong?.streamUrl ?? DefaultStreamResolver.getCachedStream(currentSong?.id ?? '');
  final rolesMap = PartySyncCoordinator.speakerRolesNotifier.value;
  final serializedRoles = rolesMap.isNotEmpty
      ? rolesMap.map((k, v) => MapEntry(k, v.name))
      : null;
  final payload = {
    'seq': seq,
    'isPlaying': isPlaying,
    'songId': currentSong?.id,
    'song': currentSong?.toMap(),
    'streamUrl': directUrl,
    'referenceHostEpochMs': now,
    'referencePositionMs': pos,
    'peers': PartySyncCoordinator._knownPeers.values.map((p) => p.toMap()).toList(),
    'peerCount': PartySyncCoordinator._knownPeers.length,
    'lanIps': PartySyncCoordinator._localIps,
    'lanPort': PartyLanAccelerator.defaultPort,
    'syncProfile': PartySyncCoordinator.syncProfileNotifier.value.name,
    if (serializedRoles != null) 'roles': serializedRoles,
  };

  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'sync_heartbeat',
    payload,
  );

  PartyLanAccelerator.sendSyncEvent('sync_heartbeat', {
    'seq': seq,
    'isPlaying': isPlaying,
    'songId': currentSong?.id,
    'song': currentSong?.toMap(),
    'streamUrl': directUrl,
    'referenceHostEpochMs': now,
    'referencePositionMs': pos,
    'peerCount': PartySyncCoordinator._knownPeers.length,
    'syncProfile': PartySyncCoordinator.syncProfileNotifier.value.name,
    if (serializedRoles != null) 'roles': serializedRoles,
  });
}

Future<void> _hostTransitionToNextImpl(
  Song nextSong, {
  List<Song>? queue,
  int? currentIndex,
}) async {
  if (!PartySyncCoordinator.isHost) {
    await audioHandler.playSong(nextSong, queue: queue, preserveUserQueue: false);
    return;
  }
  PartySyncCoordinator._cancelPendingScheduledOperations();
  await audioHandler.playSong(
    nextSong,
    queue: queue,
    preserveUserQueue: false,
    autoPlay: false,
    isPartySyncInternal: true,
  );
  await PartySyncCoordinator.notifyHostPlay(nextSong, positionMs: 0, queue: queue, currentIndex: currentIndex);
}

Future<void> _notifyHostLookaheadPrepareImpl(
  Song song, {
  List<Song>? queue,
  int? currentIndex,
}) async {
  if (!PartySyncCoordinator.isHost) return;
  final cmdId = PartySyncCoordinator._uuid.v4();
  final seq = ++PartySyncCoordinator._currentHostSeq;
  final directUrl = song.streamUrl ??
      DefaultStreamResolver.getCachedStream(song.id);

  final payload = {
    'cmdId': cmdId,
    'seq': seq,
    'song': song.toMap(),
    'songId': song.id,
    'streamUrl': directUrl,
    'currentIndex': currentIndex ?? 0,
  };

  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'sync_prepare_next',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('sync_prepare_next', payload);
}

void _notifyHostQueueUpdatedImpl(List<Song> queue, int currentIndex) {
  if (!PartySyncCoordinator.isHost) return;
  final curSong = audioHandler.currentSong;
  final isPlaying = audioHandler.playbackState.value.playing;
  final seq = ++PartySyncCoordinator._currentHostSeq;
  final queueWindow = _buildWindowedCompactQueue(queue, currentIndex, activeSongId: curSong?.id);

  final payload = {
    'seq': seq,
    'queue': queueWindow.items,
    'currentIndex': queueWindow.adjustedIndex,
    'activeSongId': curSong?.id,
    'isPlaying': isPlaying,
  };

  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'sync_queue',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('sync_queue', payload);
}
