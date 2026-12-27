part of 'party_sync_coordinator.dart';

Future<bool> _joinPartyImpl(String rawCode, {String? pin}) async {
  final client = SupabaseService.client;
  final trimmedInput = rawCode.trim().toUpperCase();
  if (trimmedInput.isEmpty) return false;

  String cleanCode = trimmedInput;
  String? inlinePin;
  if (trimmedInput.contains('#')) {
    final parts = trimmedInput.split('#');
    cleanCode = parts.first.trim();
    if (parts.length > 1) {
      inlinePin = parts[1].trim();
    }
  }
  final effectivePin = (pin != null && pin.trim().isNotEmpty) ? pin.trim() : (inlinePin ?? '');
  if (cleanCode.isEmpty || effectivePin.isEmpty) {
    return false;
  }

  await PartySyncCoordinator.leaveParty();
  await SyncPlatform.acquireWifiLocks();
  PartySyncCoordinator._clearPreloadedQueueSources();
  PartySyncCoordinator._localIps = await PartyLanAccelerator.getLocalIpAddresses();

  final roomToken = PartySyncCoordinator.deriveRoomToken(cleanCode, effectivePin);
  PartySyncCoordinator._sessionSecret = roomToken;
  PartySyncCoordinator.partyCodeNotifier.value = cleanCode;
  PartySyncCoordinator.partyPinNotifier.value = effectivePin;
  PartySyncCoordinator.roleNotifier.value = PartyRole.joiner;
  PartySyncCoordinator.clockOffsetMsNotifier.value = 0;
  PartySyncCoordinator.measuredRttMsNotifier.value = 0;
  PartySyncCoordinator.currentDriftMsNotifier.value = 0;
  PartySyncCoordinator._lastProcessedSeq = 0;
  PartySyncCoordinator._sessionEpoch++;
  PartySyncCoordinator._localPrepareSeq++;
  PartySyncCoordinator._joinStartEpochMs = DateTime.now().millisecondsSinceEpoch;
  PartySyncCoordinator._reconnectAttempts = 0;
  PartySyncCoordinator._ntpLockLogged = false;
  PartySyncCoordinator._firstBarrierLogged = false;
  PartySyncCoordinator.syncStatusDescription.value = client != null
      ? 'Connecting to $cleanCode...'
      : 'Searching for $cleanCode on Wi-Fi...';

  final selfPeer = PeerDeviceInfo(
    id: PartySyncCoordinator._clientId,
    deviceName: PartySyncCoordinator.localDeviceName,
    role: 'Speaker',
    rttMs: 0,
    lastSeen: DateTime.now(),
    isSelf: true,
  );
  PartySyncCoordinator._knownPeers.clear();
  PartySyncCoordinator._knownPeers[PartySyncCoordinator._clientId] = selfPeer;
  PartySyncCoordinator.connectedPeersNotifier.value = [selfPeer];
  PartySyncCoordinator.peerCountNotifier.value = 1;

  PartySyncCoordinator._hostAckCompleter = Completer<bool>();
  RealtimeChannel? channel;

  // Hook direct local Wi-Fi UDP acceleration
  PartyLanAccelerator.onNtpPongReceived = (payload) {
    PartySyncCoordinator._notifyHostAckReceived();
    PartySyncCoordinator._handleNtpPong(payload, channel, selfPeer);
  };

  PartyLanAccelerator.onSyncEventReceived = (event, payload) async {
    PartySyncCoordinator._notifyHostAckReceived();
    if (!PartySyncCoordinator._shouldProcessEvent(event, payload)) return;
    switch (event) {
      case 'sync_prepare':
        await PartySyncCoordinator._handleRemotePrepare(payload);
        break;
      case 'sync_prepare_next':
        await PartySyncCoordinator._handleRemotePrepareNext(payload);
        break;
      case 'sync_play':
        await PartySyncCoordinator._handleRemotePlay(payload);
        break;
      case 'sync_pause':
        PartySyncCoordinator._handleRemotePause(payload);
        break;
      case 'sync_seek':
        await PartySyncCoordinator._handleRemoteSeek(payload);
        break;
      case 'sync_heartbeat':
        PartySyncCoordinator._handleHeartbeatReconciliation(payload);
        break;
      case 'sync_queue':
        await PartySyncCoordinator._handleRemoteQueue(payload);
        break;
      case 'speaker_role_map':
        PartySyncCoordinator.handleSpeakerRoleMap(payload);
        break;
      case 'sync_profile':
        PartySyncCoordinator.handleSyncProfile(payload);
        break;
      case 'identify_speaker':
        PartySyncCoordinator.handleIdentifySpeaker(payload);
        break;
      case 'calibration_delay':
        PartySyncCoordinator.handleCalibrationDelay(payload);
        break;
      case 'peer_mix':
        PartySyncCoordinator.handlePeerMix(payload);
        break;
      case 'exclude_peer':
        PartySyncCoordinator.handleExcludePeer(payload);
        break;
    }
  };

  PartyLanAccelerator.startJoiner(cleanCode, clientId: PartySyncCoordinator._clientId, roomToken: roomToken);

  final joinPayload = {
    'peerId': PartySyncCoordinator._clientId,
    'deviceName': PartySyncCoordinator.localDeviceName,
    'lanIps': PartySyncCoordinator._localIps,
    'lanPort': PartyLanAccelerator.defaultPort,
  };
  final stateReqPayload = {'senderId': PartySyncCoordinator._clientId};

  if (client != null) {
    void subscribeJoinerChannel() {
      if (PartySyncCoordinator.role != PartyRole.joiner) return;
      final prev = PartySyncCoordinator._partyChannel;
      if (prev != null) {
        try {
          client.removeChannel(prev);
        } catch (_) {}
      }
      final ch = client.channel('party:$cleanCode');
      channel = ch;

      ch.onBroadcast(
        event: 'ntp_pong',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          PartySyncCoordinator._handleNtpPong(payload, ch, selfPeer);
        },
      );

      ch.onBroadcast(
        event: 'sync_prepare',
        callback: (payload) async {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          if (!PartySyncCoordinator._shouldProcessEvent('sync_prepare', payload)) return;
          await PartySyncCoordinator._handleRemotePrepare(payload);
        },
      );

      ch.onBroadcast(
        event: 'sync_prepare_next',
        callback: (payload) async {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          if (!PartySyncCoordinator._shouldProcessEvent('sync_prepare_next', payload)) return;
          await PartySyncCoordinator._handleRemotePrepareNext(payload);
        },
      );

      ch.onBroadcast(
        event: 'sync_queue',
        callback: (payload) async {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          if (!PartySyncCoordinator._shouldProcessEvent('sync_queue', payload)) return;
          await PartySyncCoordinator._handleRemoteQueue(payload);
        },
      );

      ch.onBroadcast(
        event: 'speaker_role_map',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          PartySyncCoordinator.handleSpeakerRoleMap(payload);
        },
      );

      ch.onBroadcast(
        event: 'sync_profile',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          PartySyncCoordinator.handleSyncProfile(payload);
        },
      );

      ch.onBroadcast(
        event: 'identify_speaker',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          PartySyncCoordinator.handleIdentifySpeaker(payload);
        },
      );

      ch.onBroadcast(
        event: 'calibration_delay',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          PartySyncCoordinator.handleCalibrationDelay(payload);
        },
      );

      ch.onBroadcast(
        event: 'peer_mix',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          PartySyncCoordinator.handlePeerMix(payload);
        },
      );

      ch.onBroadcast(
        event: 'exclude_peer',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          PartySyncCoordinator.handleExcludePeer(payload);
        },
      );

      ch.onBroadcast(
        event: 'sync_play',
        callback: (payload) async {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          if (!PartySyncCoordinator._shouldProcessEvent('sync_play', payload)) return;
          await PartySyncCoordinator._handleRemotePlay(payload);
        },
      );

      ch.onBroadcast(
        event: 'sync_pause',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          if (!PartySyncCoordinator._shouldProcessEvent('sync_pause', payload)) return;
          PartySyncCoordinator._handleRemotePause(payload);
        },
      );

      ch.onBroadcast(
        event: 'sync_seek',
        callback: (payload) async {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          if (!PartySyncCoordinator._shouldProcessEvent('sync_seek', payload)) return;
          await PartySyncCoordinator._handleRemoteSeek(payload);
        },
      );

      ch.onBroadcast(
        event: 'sync_heartbeat',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          if (!PartySyncCoordinator._shouldProcessEvent('sync_heartbeat', payload)) return;
          PartySyncCoordinator._handleHeartbeatReconciliation(payload);
        },
      );

      ch.onBroadcast(
        event: 'party_ended',
        callback: (payload) {
          if (!PartySyncCoordinator._isValidSessionPayload(payload)) return;
          PartySyncCoordinator.leaveParty();
          PartySyncCoordinator.syncStatusDescription.value = 'Host ended party session';
        },
      );

      ch.subscribe((status, [error]) {
        if (!identical(PartySyncCoordinator._partyChannel, ch)) return;
        AppLogger.debug('PartySyncCoordinator', 'Joiner channel status: $status');
        if (status == RealtimeSubscribeStatus.subscribed) {
          PartySyncCoordinator._reconnectTimer?.cancel();
          PartySyncCoordinator._reconnectTimer = null;
          PartySyncCoordinator._reconnectAttempts = 0;
          PartySyncCoordinator._sendCloudBroadcast(ch, 'peer_join', joinPayload);
          PartySyncCoordinator._sendCloudBroadcast(ch, 'request_state', stateReqPayload);
          PartyLanAccelerator.sendDirect('peer_join', joinPayload);
          PartyLanAccelerator.sendDirect('request_state', stateReqPayload);
          PartySyncCoordinator._startNtpHandshake(ch);
        } else if (status == RealtimeSubscribeStatus.closed || status == RealtimeSubscribeStatus.timedOut) {
          if (isAudioHandlerInitialized) {
            try {
              audioHandler.setSpeed(1.0);
            } catch (e) {
              AppLogger.debug('PartySyncCoordinator', 'Could not reset playback speed: $e');
            }
          }
          if (PartySyncCoordinator.role == PartyRole.joiner &&
              PartySyncCoordinator._reconnectTimer == null) {
            final attempt = PartySyncCoordinator._reconnectAttempts++;
            final baseMs = (1500 * (1 << attempt.clamp(0, 4))).clamp(1500, 20000);
            final jitterMs = (DateTime.now().microsecondsSinceEpoch % 500);
            final delayMs = baseMs + jitterMs;
            AppLogger.debug(
              'PartySyncTelemetry',
              'joiner reconnect scheduled in ${delayMs}ms (attempt=${attempt + 1})',
            );
            PartySyncCoordinator._reconnectTimer = Timer(Duration(milliseconds: delayMs), () {
              PartySyncCoordinator._reconnectTimer = null;
              subscribeJoinerChannel();
            });
          }
        }
      });

      PartySyncCoordinator._partyChannel = ch;
    }

    subscribeJoinerChannel();
  } else {
    PartyLanAccelerator.sendDirect('peer_join', joinPayload);
    PartyLanAccelerator.sendDirect('request_state', stateReqPayload);
    PartySyncCoordinator._startNtpHandshake(null);
  }

  final isHeadlessTest = client == null && Platform.environment.containsKey('FLUTTER_TEST');
  if (!isHeadlessTest) {
    try {
      await PartySyncCoordinator._hostAckCompleter!.future.timeout(
        Duration(seconds: client != null ? 5 : 3),
      );
    } catch (_) {
      await PartySyncCoordinator.leaveParty();
      PartySyncCoordinator.syncStatusDescription.value = 'Invalid PIN or party not found';
      return false;
    }
  }

  return true;
}
