part of 'party_sync_coordinator.dart';

/// Host-only: updates [PartySyncCoordinator.syncProfileNotifier] and broadcasts.
void _setSyncProfileImpl(PartySyncProfile profile) {
  if (!PartySyncCoordinator.isHost) return;
  PartySyncCoordinator.syncProfileNotifier.value = profile;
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
  }
}

/// Host-only: tells [targetPeerId] to play an identification chirp.
Future<void> _sendIdentifySpeakerImpl(String targetPeerId) async {
  if (!PartySyncCoordinator.isHost) return;
  final payload = {'targetPeerId': targetPeerId};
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
void _handleIdentifySpeakerImpl(Map<String, dynamic> payload) {
  if (payload['targetPeerId']?.toString() != PartySyncCoordinator._clientId) return;
  final now = DateTime.now().millisecondsSinceEpoch;
  if (now - _lastIdentifyEpochMs < 300) return;
  _lastIdentifyEpochMs = now;
  final chirp = AcousticChirpCalibrator.generateChirp();
  unawaited(
    PartyAcousticPlatform.playChirp(
      samples: chirp.map((e) => e.toDouble()).toList(growable: false),
    ),
  );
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

/// Applies measured acoustic delay on the targeted peer.
void _handleCalibrationDelayImpl(Map<String, dynamic> payload) {
  final targetId = payload['targetPeerId']?.toString();
  final delayMs = (payload['delayMs'] as num?)?.toInt();
  if (targetId == null || delayMs == null) return;
  final clamped = delayMs.clamp(-150, 150);
  PartySyncCoordinator.peerCalibrationDelayMsNotifier.value = Map.unmodifiable({
    ...PartySyncCoordinator.peerCalibrationDelayMsNotifier.value,
    targetId: clamped,
  });
  if (targetId == PartySyncCoordinator._clientId) {
    unawaited(SettingsManager.setHardwareAudioLatencyMs(clamped));
  }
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
  final spec = PartySpeakerRoles.specFor(role);
  unawaited(
    AudioPlatform.setPartySurround(
      enabled: role != SpeakerRole.all,
      leftGain: spec.leftGain,
      rightGain: spec.rightGain,
      diffMix: spec.diffMix,
      fallbackFloor: spec.fallbackFloor,
      highPassHz: spec.highPassHz,
      delayMs: spec.extraRearDelayMs,
    ),
  );
}
