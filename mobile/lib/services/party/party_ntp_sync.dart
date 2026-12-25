part of 'party_sync_coordinator.dart';

void _handleNtpPongImpl(
  Map<String, dynamic> payload,
  RealtimeChannel? channel,
  PeerDeviceInfo selfPeer,
) {
  final recipientId = payload['recipientId']?.toString();
  if (recipientId != PartySyncCoordinator._clientId) return;

  final t3 = DateTime.now().millisecondsSinceEpoch;
  final t0 = (payload['t0'] as num?)?.toInt();
  final t1 = (payload['t1'] as num?)?.toInt();
  final t2 = (payload['t2'] as num?)?.toInt();
  final isRolling = payload['isRolling'] == true;
  final isLan = payload['isLan'] == true;

  if (t0 != null && t1 != null && t2 != null) {
    final sample = NtpSample(t0: t0, t1: t1, t2: t2, t3: t3, isLan: isLan);
    PartySyncCoordinator._ntpSamples.add(sample);
    // Keep up to 12 LAN and 8 WAN samples independently without wiping WAN history.
    final sameTypeCount = PartySyncCoordinator._ntpSamples.where((s) => s.isLan == isLan).length;
    final maxForType = isLan ? 12 : 8;
    if (sameTypeCount > maxForType) {
      final oldestIdx = PartySyncCoordinator._ntpSamples.indexWhere((s) => s.isLan == isLan);
      if (oldestIdx != -1) {
        PartySyncCoordinator._ntpSamples.removeAt(oldestIdx);
      }
    }

    final lanSamples = PartySyncCoordinator._ntpSamples.where((s) => s.isLan).toList();
    final samplesForOffset = lanSamples.isNotEmpty ? lanSamples : PartySyncCoordinator._ntpSamples;
    final offset = NtpCalculator.calculateOffset(
      samplesForOffset,
      previousOffset: PartySyncCoordinator.clockOffsetMsNotifier.value,
    );
    PartySyncCoordinator.clockOffsetMsNotifier.value = offset;
    PartyLanAccelerator.peerClockOffsetMs = offset;
    if (isLan || !PartyLanAccelerator.isLanActiveNotifier.value) {
      PartySyncCoordinator.measuredRttMsNotifier.value = sample.rtt;
    }

    if (!PartySyncCoordinator._ntpLockLogged && PartySyncCoordinator._joinStartEpochMs > 0) {
      PartySyncCoordinator._ntpLockLogged = true;
      final ntpLockMs = t3 - PartySyncCoordinator._joinStartEpochMs;
      AppLogger.log(
        'PartySyncTelemetry',
        'ntpLockMs=$ntpLockMs rttMs=${sample.rtt} isLan=$isLan offsetMs=$offset',
      );
    }

    if (!isRolling) {
      PartySyncCoordinator.syncStatusDescription.value =
          'In Sync (RTT: ${sample.rtt}ms, Offset: ${offset}ms)';
    }

    PartySyncCoordinator._knownPeers[PartySyncCoordinator._clientId] =
        selfPeer.copyWith(rttMs: sample.rtt);
    PartySyncCoordinator.connectedPeersNotifier.value =
        PartySyncCoordinator._knownPeers.values.toList();
    PartySyncCoordinator._sendCloudBroadcast(
      channel,
      'peer_presence',
      {
        'id': PartySyncCoordinator._clientId,
        'deviceName': PartySyncCoordinator.localDeviceName,
        'role': 'Speaker',
        'rttMs': sample.rtt,
      },
    );
    PartyLanAccelerator.sendDirect('peer_presence', {
      'id': PartySyncCoordinator._clientId,
      'deviceName': PartySyncCoordinator.localDeviceName,
      'role': 'Speaker',
      'rttMs': sample.rtt,
    });
  }
}

void _startNtpHandshakeImpl(RealtimeChannel? channel) {
  PartySyncCoordinator._ntpSamples.clear();
  int pingsSent = 0;

  PartySyncCoordinator._ntpHandshakeTimer?.cancel();
  PartySyncCoordinator._ntpHandshakeTimer = Timer.periodic(const Duration(milliseconds: 150), (timer) {
    if (PartySyncCoordinator.role != PartyRole.joiner) {
      timer.cancel();
      return;
    }

    final t0 = DateTime.now().millisecondsSinceEpoch;
    PartySyncCoordinator._sendCloudBroadcast(
      channel,
      'ntp_ping',
      {
        't0': t0,
        'senderId': PartySyncCoordinator._clientId,
        'isRolling': false,
      },
    );
    PartyLanAccelerator.sendLanNtpPing(t0, PartySyncCoordinator._clientId);

    pingsSent++;
    if (pingsSent >= 8) {
      timer.cancel();
      _startRollingNtpImpl(channel);
    }
  });
}

void _startRollingNtpImpl(RealtimeChannel? channel) {
  PartySyncCoordinator._rollingNtpTimer?.cancel();
  int pingsSent = 0;

  PartySyncCoordinator._rollingNtpTimer = Timer.periodic(const Duration(milliseconds: 3000), (timer) {
    if (PartySyncCoordinator.role != PartyRole.joiner) {
      timer.cancel();
      return;
    }

    final t0 = DateTime.now().millisecondsSinceEpoch;
    final bool sendCloud = (pingsSent % 2 == 0) || !PartyLanAccelerator.isLanActiveNotifier.value;
    if (sendCloud && channel != null) {
      PartySyncCoordinator._sendCloudBroadcast(
        channel,
        'ntp_ping',
        {
          't0': t0,
          'senderId': PartySyncCoordinator._clientId,
          'isRolling': true,
        },
      );
    }
    PartyLanAccelerator.sendLanNtpPing(t0, PartySyncCoordinator._clientId, isRolling: true);
    pingsSent++;
  });
}
