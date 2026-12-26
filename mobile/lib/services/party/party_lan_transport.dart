part of 'party_lan_accelerator.dart';

Future<void> _refreshBroadcastAddressesImpl() async {
  PartyLanAccelerator._broadcastAddresses.clear();
  PartyLanAccelerator._broadcastAddresses.add(InternetAddress('255.255.255.255'));
  // Always include standard Android personal hotspot and Wi-Fi Direct broadcast subnets
  PartyLanAccelerator._broadcastAddresses.add(InternetAddress('192.168.43.255'));
  PartyLanAccelerator._broadcastAddresses.add(InternetAddress('192.168.49.255'));
  try {
    final wifiBroadcast = await SyncPlatform.getWifiBroadcastAddress();
    if (wifiBroadcast != null && wifiBroadcast.isNotEmpty) {
      PartyLanAccelerator._broadcastAddresses.add(InternetAddress(wifiBroadcast));
    }
  } catch (e) {
    AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
  }

  try {
    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        if (!addr.isLoopback) {
          final parts = addr.address.split('.');
          if (parts.length == 4) {
            PartyLanAccelerator._broadcastAddresses.add(
              InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255'),
            );
          }
        }
      }
    }
  } catch (e) {
    AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
  }
}

Future<List<String>> _getLocalIpAddressesImpl() async {
  try {
    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    return interfaces
        .expand((i) => i.addresses)
        .where((a) => !a.isLoopback)
        .map((a) => a.address)
        .toList();
  } catch (_) {
    return [];
  }
}

dynamic _canonicalizePacketValue(dynamic value) {
  if (value is Map) {
    final sorted = SplayTreeMap<String, dynamic>();
    for (final entry in value.entries) {
      sorted[entry.key.toString()] = _canonicalizePacketValue(entry.value);
    }
    return sorted;
  }
  if (value is List) {
    return value.map(_canonicalizePacketValue).toList();
  }
  return value;
}

bool _constantTimeEqualsImpl(String? a, String? b) {
  if (a == null || b == null) return false;
  final bytesA = utf8.encode(a);
  final bytesB = utf8.encode(b);
  if (bytesA.length != bytesB.length || bytesA.isEmpty) return false;
  int diff = 0;
  for (int i = 0; i < bytesA.length; i++) {
    diff |= bytesA[i] ^ bytesB[i];
  }
  return diff == 0;
}

String _computePacketSignatureImpl(
  String partyCode,
  String event,
  int ts,
  Map<String, dynamic> payload,
  String roomToken,
) {
  final canonicalPayload = jsonEncode(_canonicalizePacketValue(payload));
  final signingInput = '$partyCode|$event|$ts|$canonicalPayload';
  final hmac = Hmac(sha256, utf8.encode(roomToken));
  return hmac.convert(utf8.encode(signingInput)).toString();
}

bool _verifyIncomingPacketImpl(
  Map<String, dynamic> json, {
  required String expectedCode,
  required String? expectedRoomToken,
  int? nowEpochMs,
}) {
  final code = json['partyCode']?.toString();
  if (code == null || code != expectedCode) return false;
  if (json['payload'] is! Map) return false;

  final event = json['event']?.toString() ?? '';
  if (event.isEmpty) return false;

  if (expectedRoomToken == null || expectedRoomToken.isEmpty) return false;

  final ts = (json['ts'] as num?)?.toInt();
  final sig = json['sig']?.toString();
  if (ts == null || sig == null || sig.isEmpty) return false;

  final now = nowEpochMs ?? DateTime.now().millisecondsSinceEpoch;
  final isClockSyncPacket = event == 'ntp_ping' || event == 'ntp_pong';
  final payloadMap = Map<String, dynamic>.from(json['payload'] as Map);
  final senderKey = (payloadMap['senderId'] ?? payloadMap['peerId'])?.toString();
  final hasPeerOffset = PartyLanAccelerator._isHost &&
      senderKey != null &&
      PartyLanAccelerator.peerClockOffsets.containsKey(senderKey);
  final effectiveOffset = hasPeerOffset
      ? PartyLanAccelerator.peerClockOffsets[senderKey]!
      : (PartyLanAccelerator._isHost ? 0 : PartyLanAccelerator.peerClockOffsetMs);
  final isBootstrapEvent = event == 'joiner_probe' || event == 'peer_join' || event == 'request_state';
  final allowedSkewMs = (PartyLanAccelerator._isHost && !hasPeerOffset && isBootstrapEvent)
      ? 300000
      : PartyLanAccelerator.maxClockSkewMs;
  final expectedSenderNow = now + effectiveOffset;
  if (!isClockSyncPacket && (expectedSenderNow - ts).abs() > allowedSkewMs) {
    return false;
  }

  final expectedSig = _computePacketSignatureImpl(code, event, ts, payloadMap, expectedRoomToken);
  return _constantTimeEqualsImpl(sig, expectedSig);
}

String _encodeLanPacketImpl(String event, Map<String, dynamic> payload) {
  final packet = <String, dynamic>{
    'partyCode': PartyLanAccelerator._currentPartyCode,
    'event': event,
    'payload': payload,
  };
  if (PartyLanAccelerator._roomToken != null &&
      PartyLanAccelerator._roomToken!.isNotEmpty) {
    final ts = DateTime.now().millisecondsSinceEpoch;
    packet['ts'] = ts;
    packet['sig'] = _computePacketSignatureImpl(
      PartyLanAccelerator._currentPartyCode!,
      event,
      ts,
      payload,
      PartyLanAccelerator._roomToken!,
    );
  }
  return jsonEncode(packet);
}

void _handleIncomingDatagramImpl(Datagram datagram) {
  try {
    final text = utf8.decode(datagram.data);
    final json = jsonDecode(text) as Map<String, dynamic>?;
    if (json == null || PartyLanAccelerator._currentPartyCode == null) return;

    if (!PartyLanAccelerator.verifyIncomingPacket(
      json,
      expectedCode: PartyLanAccelerator._currentPartyCode!,
      expectedRoomToken: PartyLanAccelerator._roomToken,
    )) {
      return;
    }

    final sig = json['sig']?.toString();
    if (sig == null || PartyLanAccelerator.isReplaySignature(sig)) {
      return;
    }

    final event = json['event']?.toString() ?? '';
    final payload = Map<String, dynamic>.from(json['payload'] as Map);

    if (event == 'host_beacon' && !PartyLanAccelerator._isHost) {
      final wasUnset = PartyLanAccelerator._discoveredHostAddress == null;
      PartyLanAccelerator._discoveredHostAddress = datagram.address;
      PartyLanAccelerator._discoveredHostPort =
          (payload['port'] as num?)?.toInt() ?? PartyLanAccelerator.defaultPort;
      PartyLanAccelerator._recordLanActivity();
      if (wasUnset && PartyLanAccelerator._selfClientId != null) {
        for (int i = 0; i < 4; i++) {
          Future.delayed(Duration(milliseconds: i * 40), () {
            if (PartyLanAccelerator._discoveredHostAddress != null &&
                PartyLanAccelerator._selfClientId != null) {
              PartyLanAccelerator.sendLanNtpPing(
                DateTime.now().millisecondsSinceEpoch,
                PartyLanAccelerator._selfClientId!,
              );
            }
          });
        }
      }
      return;
    }

    if (event == 'joiner_probe' && PartyLanAccelerator._isHost) {
      final senderId = payload['senderId']?.toString();
      if (senderId != null && senderId.isNotEmpty) {
        PartyLanAccelerator._registeredJoiners[senderId] = LanJoinerPeer(
          id: senderId,
          address: datagram.address,
          port: datagram.port,
          lastSeen: DateTime.now(),
        );
      }
      PartyLanAccelerator._recordLanActivity();
      PartyLanAccelerator.sendDirect(
        'host_beacon',
        {
          'code': PartyLanAccelerator._currentPartyCode,
          'port': PartyLanAccelerator.defaultPort,
          'timestamp': DateTime.now().millisecondsSinceEpoch,
        },
        targetAddress: datagram.address,
        targetPort: datagram.port,
      );
      return;
    }

    if (event == 'ntp_ping' && PartyLanAccelerator._isHost) {
      final t1 = DateTime.now().millisecondsSinceEpoch;
      final t0 = (payload['t0'] as num?)?.toInt();
      final senderId = payload['senderId']?.toString();
      final isRolling = payload['isRolling'] == true;
      if (senderId != null && senderId.isNotEmpty) {
        if (t0 != null) {
          PartyLanAccelerator.peerClockOffsets[senderId] = t0 - t1;
        }
        PartyLanAccelerator._registeredJoiners[senderId] = LanJoinerPeer(
          id: senderId,
          address: datagram.address,
          port: datagram.port,
          lastSeen: DateTime.now(),
        );
      }
      PartyLanAccelerator._recordLanActivity();
      if (t0 != null && senderId != null) {
        final t2 = DateTime.now().millisecondsSinceEpoch;
        PartyLanAccelerator.sendLanNtpPong(
          t0,
          t1,
          t2,
          senderId,
          datagram.address,
          datagram.port,
          isRolling: isRolling,
        );
      }
      return;
    }

    if (event == 'ntp_pong' && !PartyLanAccelerator._isHost) {
      PartyLanAccelerator._recordLanActivity();
      payload['isLan'] = true;
      PartyLanAccelerator.onNtpPongReceived?.call(payload);
      return;
    }

    if (!PartyLanAccelerator._isHost ||
        event == 'peer_join' ||
        event == 'peer_presence' ||
        event == 'peer_leave' ||
        event == 'peer_ready' ||
        event == 'request_state' ||
        event == 'sync_queue_add') {
      PartyLanAccelerator._recordLanActivity();
      PartyLanAccelerator.onSyncEventReceived?.call(event, payload);
    }
  } catch (e) {
    AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
  }
}
