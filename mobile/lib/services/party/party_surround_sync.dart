part of 'party_sync_coordinator.dart';

/// Host-only: updates [PartySyncCoordinator.syncProfileNotifier] and broadcasts.
void _setSyncProfileImpl(PartySyncProfile profile) {
  if (!PartySyncCoordinator.isHost) return;
  PartySyncCoordinator.syncProfileNotifier.value = profile;
  unawaited(
    BatteryOptimizationService.setKeepScreenOn(
      profile == PartySyncProfile.sameRoom,
    ),
  );
  final payload = {'syncProfile': profile.name};
  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'sync_profile',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('sync_profile', payload);
}

/// Applies host's sync profile on joiners (defaults safely to listenTogether).
void _handleSyncProfileImpl(Map<String, dynamic> payload) {
  final raw = payload['syncProfile']?.toString();
  if (raw == null || raw.isEmpty) return;
  final next = raw == PartySyncProfile.sameRoom.name
      ? PartySyncProfile.sameRoom
      : PartySyncProfile.listenTogether;
  if (PartySyncCoordinator.syncProfileNotifier.value != next) {
    PartySyncCoordinator.syncProfileNotifier.value = next;
    unawaited(
      BatteryOptimizationService.setKeepScreenOn(
        next == PartySyncProfile.sameRoom,
      ),
    );
  }
}

/// Host-only: tells [targetPeerId] to play an identification chirp,
/// optionally scheduled at [playAtEpochMs] on the shared host clock.
Future<void> _sendIdentifySpeakerImpl(
  String targetPeerId, {
  int? playAtEpochMs,
}) async {
  if (!PartySyncCoordinator.isHost) return;
  final payload = <String, dynamic>{
    'targetPeerId': targetPeerId,
    if (playAtEpochMs != null) 'playAtEpochMs': playAtEpochMs,
  };
  _handleIdentifySpeakerImpl(payload);
  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'identify_speaker',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('identify_speaker', payload);
}

int _lastIdentifyEpochMs = 0;

/// Plays an identification chirp if targeted (300 ms debounce for LAN + cloud).
/// When `playAtEpochMs` is provided, schedules playback on the shared clock so
/// network transit jitter does not pollute acoustic calibration measurements.
void _handleIdentifySpeakerImpl(Map<String, dynamic> payload) {
  if (payload['targetPeerId']?.toString() != PartySyncCoordinator._clientId) return;
  final now = DateTime.now().millisecondsSinceEpoch;
  if (now - _lastIdentifyEpochMs < 300) return;
  _lastIdentifyEpochMs = now;

  void fire() {
    final chirp = AcousticChirpCalibrator.generateChirp();
    unawaited(
      PartyAcousticPlatform.playChirp(
        samples: chirp.map((e) => e.toDouble()).toList(growable: false),
      ),
    );
  }

  final playAtEpochMs = (payload['playAtEpochMs'] as num?)?.toInt();
  if (playAtEpochMs != null && playAtEpochMs > 0) {
    final estimatedHostNow = now + PartySyncCoordinator.clockOffsetMsNotifier.value;
    final waitMs = playAtEpochMs - estimatedHostNow;
    if (waitMs > 10) {
      Timer(Duration(milliseconds: waitMs), fire);
      return;
    }
  }
  fire();
}

/// Host-only: broadcasts measured acoustic delay for [targetPeerId].
void _broadcastCalibrationDelayImpl(String targetPeerId, int delayMs) {
  if (!PartySyncCoordinator.isHost) return;
  final clamped = delayMs.clamp(-150, 150);
  PartySyncCoordinator.peerCalibrationDelayMsNotifier.value = Map.unmodifiable({
    ...PartySyncCoordinator.peerCalibrationDelayMsNotifier.value,
    targetPeerId: clamped,
  });
  final payload = {'targetPeerId': targetPeerId, 'delayMs': clamped};
  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'calibration_delay',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('calibration_delay', payload);
}

/// Stores measured acoustic delay strictly for this party session
/// (never overwrites the user's saved manual latency setting).
void _handleCalibrationDelayImpl(Map<String, dynamic> payload) {
  final targetId = payload['targetPeerId']?.toString();
  final delayMs = (payload['delayMs'] as num?)?.toInt();
  if (targetId == null || delayMs == null) return;
  final clamped = delayMs.clamp(-150, 150);
  PartySyncCoordinator.peerCalibrationDelayMsNotifier.value = Map.unmodifiable({
    ...PartySyncCoordinator.peerCalibrationDelayMsNotifier.value,
    targetId: clamped,
  });
}

/// Broadcasts Room Surround (Beta) role assignments over LAN + cloud (host only).
void _broadcastSpeakerRolesImpl(Map<String, SpeakerRole> assignments) {
  if (!PartySyncCoordinator.isHost) return;
  final payload = PartySpeakerRoles.toPayload(assignments);
  _handleSpeakerRoleMapImpl(payload);
  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'speaker_role_map',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('speaker_role_map', payload);
}

/// Applies the authoritative role map and pushes the local role to native DSP.
void _handleSpeakerRoleMapImpl(Map<String, dynamic> payload) {
  final roles = PartySpeakerRoles.fromPayload(payload);
  PartySyncCoordinator.speakerRolesNotifier.value = Map.unmodifiable(roles);
  final role = roles[PartySyncCoordinator._clientId] ?? SpeakerRole.all;
  if (PartySyncCoordinator.activeSpeakerRoleNotifier.value == role) return;
  PartySyncCoordinator.activeSpeakerRoleNotifier.value = role;
  _pushLocalSurroundDsp();
}

void _pushLocalSurroundDsp() {
  final role = PartySyncCoordinator.activeSpeakerRoleNotifier.value;
  final id = PartySyncCoordinator._clientId;
  final muted = PartySyncCoordinator.peerMutedNotifier.value[id] ?? false;
  final vol = (PartySyncCoordinator.peerVolumeNotifier.value[id] ?? 1.0)
      .clamp(0.0, 1.0);
  final gainScale = muted ? 0.0 : vol;
  final spec = PartySpeakerRoles.specFor(role);
  final enabled = role != SpeakerRole.all || muted || vol < 0.999;
  unawaited(
    AudioPlatform.setPartySurround(
      enabled: enabled,
      leftGain: spec.leftGain * gainScale,
      rightGain: spec.rightGain * gainScale,
      diffMix: spec.diffMix,
      fallbackFloor: spec.fallbackFloor,
      highPassHz: spec.highPassHz,
      delayMs: spec.extraRearDelayMs,
    ),
  );
}

/// Host-only: updates per-peer volume trim (`0..1`) and mute state.
void _broadcastPeerMixImpl(
  String peerId, {
  double? volume,
  bool? muted,
}) {
  if (!PartySyncCoordinator.isHost) return;
  final nextVol = (volume ??
          PartySyncCoordinator.peerVolumeNotifier.value[peerId] ??
          1.0)
      .clamp(0.0, 1.0);
  final nextMuted = muted ??
      PartySyncCoordinator.peerMutedNotifier.value[peerId] ??
      false;
  final payload = {
    'targetPeerId': peerId,
    'volume': nextVol,
    'muted': nextMuted,
  };
  _handlePeerMixImpl(payload);
  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'peer_mix',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('peer_mix', payload);
}

void _handlePeerMixImpl(Map<String, dynamic> payload) {
  final targetId = payload['targetPeerId']?.toString();
  if (targetId == null || targetId.isEmpty) return;
  final vol = (payload['volume'] as num?)?.toDouble();
  final muted = payload['muted'] as bool?;
  if (vol != null) {
    PartySyncCoordinator.peerVolumeNotifier.value = Map.unmodifiable({
      ...PartySyncCoordinator.peerVolumeNotifier.value,
      targetId: vol.clamp(0.0, 1.0),
    });
  }
  if (muted != null) {
    PartySyncCoordinator.peerMutedNotifier.value = Map.unmodifiable({
      ...PartySyncCoordinator.peerMutedNotifier.value,
      targetId: muted,
    });
  }
  if (targetId == PartySyncCoordinator._clientId) {
    _pushLocalSurroundDsp();
  }
}

/// Host-only: pauses/excludes a mismatched peer in Same Room mode (#7).
void _sendExcludePeerImpl(String targetPeerId, String reason) {
  if (!PartySyncCoordinator.isHost) return;
  final payload = {'targetPeerId': targetPeerId, 'reason': reason};
  PartySyncCoordinator._sendCloudBroadcast(
    PartySyncCoordinator._partyChannel,
    'exclude_peer',
    payload,
  );
  PartyLanAccelerator.sendSyncEvent('exclude_peer', payload);
}

void _handleExcludePeerImpl(Map<String, dynamic> payload) {
  if (payload['targetPeerId']?.toString() != PartySyncCoordinator._clientId) return;
  _excludedFromSongId = audioHandler.currentSong?.id;
  unawaited(audioHandler.pause(isPartyDriven: true));
  PartySyncCoordinator.syncStatusDescription.value =
      payload['reason']?.toString() ?? 'Excluded from Same Room sync';
}

String? _excludedFromSongId;

/// Resets all in-memory Room Surround session state on leave.
void _resetSurroundStateImpl() {
  _excludedFromSongId = null;
  PartySyncCoordinator.syncProfileNotifier.value = PartySyncProfile.listenTogether;
  PartySyncCoordinator.activeSpeakerRoleNotifier.value = SpeakerRole.all;
  PartySyncCoordinator.speakerRolesNotifier.value = const {};
  PartySyncCoordinator.peerCalibrationDelayMsNotifier.value = const {};
  PartySyncCoordinator.peerVolumeNotifier.value = const {};
  PartySyncCoordinator.peerMutedNotifier.value = const {};
  unawaited(BatteryOptimizationService.setKeepScreenOn(false));
  unawaited(AudioPlatform.setPartySurround(enabled: false));
}
