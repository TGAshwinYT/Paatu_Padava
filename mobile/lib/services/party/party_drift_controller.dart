part of 'party_sync_coordinator.dart';

const int _maxLookaheadEntries = 40;
final Set<String> _lookaheadAckedSongIds = <String>{};
final Set<String> _lookaheadPreparedIds = <String>{};

void _rememberLookaheadId(Set<String> set, String id) {
  if (id.isEmpty) return;
  if (set.add(id) && set.length > _maxLookaheadEntries) {
    set.remove(set.first);
  }
}
double _lastAppliedSpeed = 1.0;
int _lastScheduledPlayActualEpochMs = 0;
final DriftSmoother _driftSmoother = DriftSmoother();

void _applySmoothedSpeed(double targetSpeed) {
  if ((targetSpeed - _lastAppliedSpeed).abs() < 0.002) return;
  _lastAppliedSpeed = targetSpeed;
  audioHandler.setSpeed(targetSpeed);
}

void _prewarmUpcomingTracksImpl(List<dynamic>? rawQueue, {int currentIndex = 0}) {
  if (rawQueue == null || rawQueue.isEmpty) return;
  try {
    final upcoming = rawQueue
        .skip(currentIndex + 1)
        .take(3)
        .whereType<Map>()
        .map((m) => Song.fromMap(Map<String, dynamic>.from(m)))
        .toList();
    if (upcoming.isNotEmpty) {
      DefaultStreamResolver.prewarmSongs(upcoming);
    }
  } catch (e) {
    AppLogger.debug('PartySyncCoordinator', 'prewarmUpcomingTracks error: $e');
  }
}

void _handleHeartbeatReconciliationImpl(Map<String, dynamic> payload) {
  if (PartySyncCoordinator.role != PartyRole.joiner) return;
  if (payload['syncProfile'] != null) {
    PartySyncCoordinator.handleSyncProfile(payload);
  }
  if (payload['roles'] is Map) {
    PartySyncCoordinator.handleSpeakerRoleMap(payload);
  }
  if (PartySyncCoordinator._isSyncLoading) return;
  if (PartySyncCoordinator._pendingScheduledPlayTimer?.isActive == true) return;
  if (PartySyncCoordinator._pendingPrepareCmdId != null) return;

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  if (nowMs - _lastScheduledPlayActualEpochMs < 2500) return;

  final isPlaying = payload['isPlaying'] as bool? ?? false;
  if (!isPlaying) {
    if (audioHandler.playbackState.value.playing) {
      audioHandler.pause(isPartyDriven: true);
    }
    _applySmoothedSpeed(1.0);
    PartySyncCoordinator.syncStatusDescription.value = 'Paused by Host';
    return;
  }

  final refHostEpochMs = (payload['referenceHostEpochMs'] as num?)?.toInt();
  final refPosMs = (payload['referencePositionMs'] as num?)?.toInt();
  if (refHostEpochMs == null || refPosMs == null) return;

  final heartbeatSongId = payload['songId']?.toString();
  final currentSongId = audioHandler.currentSong?.id;
  if (_excludedFromSongId != null && _excludedFromSongId == heartbeatSongId) {
    return;
  }
  if (_excludedFromSongId != null &&
      heartbeatSongId != null &&
      heartbeatSongId != _excludedFromSongId) {
    _excludedFromSongId = null;
  }
  if (heartbeatSongId != null &&
      heartbeatSongId.isNotEmpty &&
      heartbeatSongId != currentSongId &&
      payload['song'] is Map) {
    PartySyncCoordinator._isSyncLoading = true;
    unawaited(
      PartySyncCoordinator._handleRemotePlay({
        ...payload,
        'startAtEpochMs': refHostEpochMs,
        'positionMs': refPosMs,
      }).whenComplete(() => PartySyncCoordinator._isSyncLoading = false),
    );
    return;
  }

  // E4: Resume joiner if host is playing and neither interrupted nor paused manually/unplugged (N2)
  if (!audioHandler.playbackState.value.playing &&
      !audioHandler.isAudioInterrupted &&
      !audioHandler.isUserOrNoisyPaused &&
      audioHandler.currentSong != null) {
    unawaited(audioHandler.play());
  }

  final expectedPos = ScheduledPlaybackCalculator.calculateExpectedPositionMs(
    referenceHostEpochMs: refHostEpochMs,
    referenceTrackPositionMs: refPosMs,
    currentLocalEpochMs: nowMs,
    clockOffsetMs: PartySyncCoordinator.clockOffsetMsNotifier.value,
    bluetoothDelayMs: PartySyncCoordinator._effectiveBluetoothDelayMs,
    hardwareLatencyMs: PartySyncCoordinator._effectiveHardwareLatencyMs,
    isPlaying: isPlaying,
  );

  final currentPos = audioHandler.player.position.inMilliseconds;
  final drift = currentPos - expectedPos;
  PartySyncCoordinator.currentDriftMsNotifier.value = drift;

  final profile = PartySyncCoordinator.syncProfileNotifier.value;
  final isLan = PartyLanAccelerator.isLanActiveNotifier.value;
  final rtt = PartySyncCoordinator.measuredRttMsNotifier.value.round();
  final deadband = DriftReconciler.calculateAdaptiveDeadband(
    rttMs: rtt,
    isLan: isLan,
    profile: profile,
  );
  final microMax = DriftReconciler.calculateAdaptiveMicroAdjustMax(rttMs: rtt, isLan: isLan);

  _driftSmoother.addSample(drift);
  final action = _driftSmoother.computeAction(
    currentPositionMs: currentPos,
    expectedPositionMs: expectedPos,
    deadbandMs: deadband,
    microAdjustMaxMs: microMax,
    wasInSync: PartySyncCoordinator.syncStatusDescription.value.startsWith('In Sync'),
    profile: profile,
  );

  if (action.isHardSeek && action.seekTargetMs != null) {
    if (audioHandler.queueHandler.crossfadeEngine.isCrossfading) {
      return;
    }
    if (nowMs - PartySyncCoordinator._lastHardSeekEpochMs < 8000) {
      final speed = action.driftMs > 0 ? 0.96 : 1.04;
      _applySmoothedSpeed(speed);
      PartySyncCoordinator.syncStatusDescription.value = 'Stabilizing buffer (${speed}x)';
      return;
    }
    PartySyncCoordinator._lastHardSeekEpochMs = nowMs;

    AppLogger.debug('PartySyncCoordinator', 'Macro-drift hard seek of ${drift}ms to ${action.seekTargetMs}ms');
    final priorVolume = audioHandler.player.volume;
    audioHandler.player.setVolume(0.0).then((_) async {
      try {
        if (PartySyncCoordinator.role != PartyRole.joiner) return;
        await audioHandler.seek(Duration(milliseconds: action.seekTargetMs!), isPartyDriven: true);
        _lastScheduledPlayActualEpochMs = DateTime.now().millisecondsSinceEpoch;
        _driftSmoother.reset();
        _applySmoothedSpeed(1.0);
        PartySyncCoordinator.syncStatusDescription.value = 'In Sync';
      } finally {
        await audioHandler.player.setVolume(priorVolume);
      }
    }).catchError((Object e) {
      AppLogger.debug('PartySyncCoordinator', 'Hard seek volume recovery notice: $e');
    });
  } else if (action.isMicroAdjusting) {
    _applySmoothedSpeed(action.playbackSpeed);
    final pct = ((action.playbackSpeed - 1.0) * 100).toStringAsFixed(1);
    PartySyncCoordinator.syncStatusDescription.value =
        action.playbackSpeed > 1.0 ? 'Catching up (+$pct%)' : 'Slowing down ($pct%)';
  } else {
    _applySmoothedSpeed(1.0);
    PartySyncCoordinator.syncStatusDescription.value = 'In Sync (|drift| < ${deadband}ms)';
  }
}
