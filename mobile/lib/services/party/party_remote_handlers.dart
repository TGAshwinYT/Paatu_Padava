part of 'party_sync_coordinator.dart';

Future<void> _handleRemotePrepareNextImpl(Map<String, dynamic> payload) async {
  try {
    final songData = payload['song'] as Map<dynamic, dynamic>?;
    final songId = payload['songId']?.toString();
    if (songData == null && songId == null) return;
    final song = songData != null
        ? Song.fromMap(Map<String, dynamic>.from(songData))
        : null;
    if (song == null) return;

    final localCopy = PartySyncCoordinator.resolveLocalDownloadedCopy(song);
    if (localCopy == null) {
      final rawUrl = payload['streamUrl']?.toString() ?? song.streamUrl;
      final directUrl = (rawUrl != null &&
              rawUrl.isNotEmpty &&
              !PartySyncCoordinator.isIpBoundStreamUrl(rawUrl))
          ? PartySyncCoordinator._optimizeStreamUrlForNetwork(rawUrl)
          : null;
      if (directUrl != null && directUrl.isNotEmpty) {
        DefaultStreamResolver.cacheStream(song.id, directUrl);
      } else {
        await DefaultStreamResolver.prewarmSongs([song]);
      }
    }

    _rememberLookaheadId(_lookaheadPreparedIds, song.id);
    final ackPayload = {
      'peerId': PartySyncCoordinator._clientId,
      'cmdId': payload['cmdId'],
      'songId': song.id,
      'lookahead': true,
    };
    PartyLanAccelerator.sendDirect('peer_ready', ackPayload);
    PartySyncCoordinator._sendCloudBroadcast(
      PartySyncCoordinator._partyChannel,
      'peer_ready',
      ackPayload,
    );
  } catch (e) {
    AppLogger.debug('PartySyncCoordinator', 'handleRemotePrepareNext error: $e');
  }
}

Future<void> _handleRemotePrepareImpl(Map<String, dynamic> payload) async {
  PartySyncCoordinator._cancelPendingScheduledOperations();
  final myPrepareSeq = ++PartySyncCoordinator._localPrepareSeq;
  final prepareStartMs = DateTime.now().millisecondsSinceEpoch;
  try {
    final songData = payload['song'] as Map<dynamic, dynamic>?;
    final songId = payload['songId']?.toString();
    final rawStreamUrl = payload['streamUrl']?.toString() ??
        (songData != null ? songData['streamUrl']?.toString() : null);
    Song? song;
    if (songData != null) {
      song = Song.fromMap(Map<String, dynamic>.from(songData));
    }
    bool hasLocalFile = false;
    if (song != null) {
      final localCopy = PartySyncCoordinator.resolveLocalDownloadedCopy(song);
      if (localCopy != null) {
        song = localCopy;
        hasLocalFile = true;
      } else {
        final directStreamUrl = (rawStreamUrl != null &&
                !PartySyncCoordinator.isIpBoundStreamUrl(rawStreamUrl))
            ? PartySyncCoordinator._optimizeStreamUrlForNetwork(rawStreamUrl)
            : null;
        if (directStreamUrl != null && directStreamUrl.isNotEmpty) {
          song.streamUrl = directStreamUrl;
          DefaultStreamResolver.cacheStream(song.id, directStreamUrl);
        } else if (PartySyncCoordinator.isIpBoundStreamUrl(song.streamUrl)) {
          song.streamUrl = null;
        }
      }
    }

    final positionMs = (payload['positionMs'] as num?)?.toInt() ?? 0;
    final currentSong = audioHandler.currentSong;
    final bool isSameSong = (song != null && currentSong?.id == song.id) ||
        (songId != null && currentSong?.id == songId);

    if (!isSameSong && song != null) {
      PartySyncCoordinator._isSyncLoading = true;
      PartySyncCoordinator.syncStatusDescription.value = hasLocalFile
          ? 'Ready (local file): "${song.title}"'
          : 'Preparing "${song.title}"...';
      try {
        final rawQueue = payload['queue'] as List<dynamic>?;
        List<Song>? queue;
        if (rawQueue != null && rawQueue.isNotEmpty) {
          queue = rawQueue.map((item) => Song.fromMap(Map<String, dynamic>.from(item as Map))).toList();
        }
        await audioHandler.playSong(
          song,
          queue: queue ?? [song],
          preserveUserQueue: false,
          isPartySyncInternal: true,
          autoPlay: false,
        );
        if (!hasLocalFile) {
          PartySyncCoordinator._prewarmUpcomingTracks(
            rawQueue,
            currentIndex: (payload['currentIndex'] as num?)?.toInt() ?? 0,
          );
        }
      } finally {
        PartySyncCoordinator._isSyncLoading = false;
      }
    }

    if (myPrepareSeq != PartySyncCoordinator._localPrepareSeq) {
      AppLogger.debug('PartySyncCoordinator', 'Prepare superseded during stream load; dropping stale ACK.');
      return;
    }

    await audioHandler.pause(isPartyDriven: true);
    if (positionMs > 0) {
      await audioHandler.seek(Duration(milliseconds: positionMs), isPartyDriven: true);
    } else {
      await audioHandler.seek(Duration.zero, isPartyDriven: true);
    }

    final resolvedSong = audioHandler.currentSong ?? song;
    final ackPayload = {
      'peerId': PartySyncCoordinator._clientId,
      'cmdId': payload['cmdId'],
      'epoch': payload['epoch'],
      'songId': songId ?? song?.id,
      'hasLocalFile': hasLocalFile,
      'source': resolvedSong?.source,
      'durationSec': resolvedSong?.duration,
    };
    if (!PartySyncCoordinator._firstBarrierLogged && PartySyncCoordinator._joinStartEpochMs > 0) {
      PartySyncCoordinator._firstBarrierLogged = true;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      AppLogger.log(
        'PartySyncTelemetry',
        'streamResolveMs=${nowMs - prepareStartMs} firstBarrierMs=${nowMs - PartySyncCoordinator._joinStartEpochMs} localFile=$hasLocalFile',
      );
    }
    PartyLanAccelerator.sendDirect('peer_ready', ackPayload);
    PartySyncCoordinator._sendCloudBroadcast(
      PartySyncCoordinator._partyChannel,
      'peer_ready',
      ackPayload,
    );
    PartySyncCoordinator.syncStatusDescription.value =
        hasLocalFile ? 'Ready (local file)' : 'Ready (waiting for host)';
  } catch (e) {
    AppLogger.debug('PartySyncCoordinator', 'handleRemotePrepare error: $e');
  }
}

Future<void> _handleRemotePlayImpl(Map<String, dynamic> payload) async {
  PartySyncCoordinator._cancelPendingScheduledOperations();
  final myPlaySeq = ++PartySyncCoordinator._localPrepareSeq;

  try {
    final songData = payload['song'] as Map<dynamic, dynamic>?;
    final songId = payload['songId']?.toString();
    final rawStreamUrl = payload['streamUrl']?.toString() ??
        (songData != null ? songData['streamUrl']?.toString() : null);
    final directStreamUrl = rawStreamUrl != null
        ? PartySyncCoordinator._optimizeStreamUrlForNetwork(rawStreamUrl)
        : null;
    Song? song;
    if (songData != null) {
      song = Song.fromMap(Map<String, dynamic>.from(songData));
    }
    if (song != null && directStreamUrl != null && directStreamUrl.isNotEmpty) {
      song.streamUrl = directStreamUrl;
      DefaultStreamResolver.cacheStream(song.id, directStreamUrl);
    }

    final positionMs = (payload['positionMs'] as num?)?.toInt() ?? 0;
    final startAtEpochMs = (payload['startAtEpochMs'] as num?)?.toInt() ?? 0;
    final refHostEpoch = (payload['referenceHostEpochMs'] as num?)?.toInt() ?? startAtEpochMs;
    final refHostPos = (payload['referencePositionMs'] as num?)?.toInt() ?? positionMs;
    final isHostPlaying = payload['isPlaying'] != false;

    final currentSong = audioHandler.currentSong;
    final bool isSameSong = (song != null && currentSong?.id == song.id) ||
        (songId != null && currentSong?.id == songId);

    if (!isSameSong && song != null) {
      PartySyncCoordinator._isSyncLoading = true;
      PartySyncCoordinator.syncStatusDescription.value = 'Syncing "${song.title}"...';
      try {
        final rawQueue = payload['queue'] as List<dynamic>?;
        List<Song>? queue;
        if (rawQueue != null && rawQueue.isNotEmpty) {
          queue = rawQueue.map((item) => Song.fromMap(Map<String, dynamic>.from(item as Map))).toList();
        }
        await audioHandler.playSong(
          song,
          queue: queue ?? [song],
          preserveUserQueue: false,
          isPartySyncInternal: true,
          autoPlay: false,
        );
        PartySyncCoordinator._prewarmUpcomingTracks(
          rawQueue,
          currentIndex: (payload['currentIndex'] as num?)?.toInt() ?? 0,
        );
      } finally {
        PartySyncCoordinator._isSyncLoading = false;
      }
    }

    if (myPlaySeq != PartySyncCoordinator._localPrepareSeq) {
      AppLogger.debug('PartySyncCoordinator', 'Play superseded during stream load; aborting stale play.');
      return;
    }

    await audioHandler.pause(isPartyDriven: true);
    if (positionMs > 0) {
      await audioHandler.seek(Duration(milliseconds: positionMs), isPartyDriven: true);
    } else {
      await audioHandler.seek(Duration.zero, isPartyDriven: true);
    }

    final hardwareLatencyMs = PartySyncCoordinator._effectiveHardwareLatencyMs;
    final bluetoothDelayMs = PartySyncCoordinator._effectiveBluetoothDelayMs;
    final latencyOffsetMs = bluetoothDelayMs + hardwareLatencyMs;

    final nowLocal = DateTime.now().millisecondsSinceEpoch;
    final estimatedHostTimeMs = nowLocal + PartySyncCoordinator.clockOffsetMs;
    final bool hasScheduledStart = startAtEpochMs > 0;
    final remainingDelayMs = hasScheduledStart
        ? (startAtEpochMs - estimatedHostTimeMs - latencyOffsetMs)
        : 0;

    if (hasScheduledStart && remainingDelayMs > 15) {
      PartySyncCoordinator._pendingScheduledPlayTimer?.cancel();
      PartySyncCoordinator._pendingScheduledPlayTimer = Timer(Duration(milliseconds: remainingDelayMs), () {
        if (PartySyncCoordinator.role != PartyRole.joiner) return;
        _lastScheduledPlayActualEpochMs = DateTime.now().millisecondsSinceEpoch;
        audioHandler.play().catchError((e) {
          AppLogger.debug('PartySyncCoordinator', 'Joiner play error: $e');
        });
        PartySyncCoordinator.syncStatusDescription.value = 'In Sync';
      });
    } else {
      final targetPosMs = (hasScheduledStart && refHostEpoch > 0)
          ? ScheduledPlaybackCalculator.calculateExpectedPositionMs(
              referenceHostEpochMs: refHostEpoch,
              referenceTrackPositionMs: refHostPos,
              currentLocalEpochMs: nowLocal,
              clockOffsetMs: PartySyncCoordinator.clockOffsetMs,
              bluetoothDelayMs: bluetoothDelayMs,
              hardwareLatencyMs: hardwareLatencyMs,
              isPlaying: isHostPlaying,
            )
          : positionMs;

      if (targetPosMs > 0) {
        await audioHandler.seek(Duration(milliseconds: targetPosMs), isPartyDriven: true);
      }
      if (isHostPlaying) {
        _lastScheduledPlayActualEpochMs = DateTime.now().millisecondsSinceEpoch;
        audioHandler.play().catchError((e) {
          AppLogger.debug('PartySyncCoordinator', 'Joiner immediate play error: $e');
        });
      } else {
        await audioHandler.pause(isPartyDriven: true);
      }
      PartySyncCoordinator.syncStatusDescription.value = 'In Sync';
    }
  } catch (e) {
    AppLogger.debug('PartySyncCoordinator', 'handleRemotePlay error: $e');
  }
}

void _handleRemotePauseImpl(Map<String, dynamic> payload) {
  PartySyncCoordinator._cancelPendingScheduledOperations();
  final posMs = (payload['positionMs'] as num?)?.toInt();
  audioHandler.pause(isPartyDriven: true);
  if (posMs != null && posMs > 0) {
    audioHandler.seek(Duration(milliseconds: posMs), isPartyDriven: true);
  }
  PartySyncCoordinator.syncStatusDescription.value = 'Host Paused';
}

Future<void> _handleRemoteSeekImpl(Map<String, dynamic> payload) async {
  PartySyncCoordinator._cancelPendingScheduledOperations();
  final posMs = (payload['positionMs'] as num?)?.toInt() ?? 0;
  final startAtEpochMs = (payload['startAtEpochMs'] as num?)?.toInt();
  if (startAtEpochMs != null && startAtEpochMs > 0) {
    await audioHandler.pause(isPartyDriven: true);
    await audioHandler.seek(Duration(milliseconds: posMs), isPartyDriven: true);

    final hardwareLatencyMs = PartySyncCoordinator._effectiveHardwareLatencyMs;
    final bluetoothDelayMs = PartySyncCoordinator._effectiveBluetoothDelayMs;
    final latencyOffsetMs = bluetoothDelayMs + hardwareLatencyMs;

    final nowLocal = DateTime.now().millisecondsSinceEpoch;
    final estHostTime = nowLocal + PartySyncCoordinator.clockOffsetMs;
    final remainingDelayMs = startAtEpochMs - estHostTime - latencyOffsetMs;

    if (remainingDelayMs > 15) {
      PartySyncCoordinator._pendingSeekTimer = Timer(Duration(milliseconds: remainingDelayMs), () {
        if (PartySyncCoordinator.role != PartyRole.joiner) return;
        audioHandler.play().catchError((_) => null);
      });
      return;
    }
    audioHandler.play().catchError((_) => null);
    return;
  }
  await audioHandler.seek(Duration(milliseconds: posMs), isPartyDriven: true);
}

void _registerHostPeer(Map<String, dynamic> payload, {required bool isJoin}) {
  final peerId = (payload['peerId'] ?? payload['id'])?.toString();
  if (peerId == null || peerId == PartySyncCoordinator._clientId) return;
  final devName = payload['deviceName']?.toString() ?? 'Guest Phone';
  final rtt = (payload['rttMs'] as num?)?.toInt() ?? 0;
  PartySyncCoordinator._knownPeers[peerId] = PeerDeviceInfo(
    id: peerId,
    deviceName: devName,
    role: 'Speaker',
    rttMs: rtt,
    lastSeen: DateTime.now(),
  );
  PartySyncCoordinator.connectedPeersNotifier.value = PartySyncCoordinator._knownPeers.values.toList();
  PartySyncCoordinator.peerCountNotifier.value = PartySyncCoordinator._knownPeers.length;
  if (isJoin) {
    final peerLanIps = (payload['lanIps'] as List<dynamic>?)?.map((e) => e.toString()).toList();
    final peerPort = (payload['lanPort'] as num?)?.toInt() ?? PartyLanAccelerator.defaultPort;
    if (peerLanIps != null) {
      for (final ip in peerLanIps) {
        PartyLanAccelerator.registerPeerAddress(peerId, ip, peerPort);
      }
    }
    PartySyncCoordinator._broadcastCurrentState();
  }
}

void _removeHostPeer(Map<String, dynamic> payload) {
  final peerId = (payload['id'] ?? payload['peerId'])?.toString();
  if (peerId == null) return;
  PartySyncCoordinator._knownPeers.remove(peerId);
  PartySyncCoordinator.connectedPeersNotifier.value = PartySyncCoordinator._knownPeers.values.toList();
  PartySyncCoordinator.peerCountNotifier.value = PartySyncCoordinator._knownPeers.length;
  PartySyncCoordinator._broadcastCurrentState();
}
