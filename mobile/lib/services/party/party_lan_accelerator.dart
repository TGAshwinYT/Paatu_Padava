import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import '../../platform/sync_platform.dart';
import '../platform/app_logger.dart';

part 'party_lan_transport.dart';

/// Represents a registered Joiner device on the local Wi-Fi network
class LanJoinerPeer {
  final String id;
  final InternetAddress address;
  final int port;
  DateTime lastSeen;
  LanJoinerPeer({required this.id, required this.address, required this.port, required this.lastSeen});
}

/// Direct Local Wi-Fi (LAN) Socket Transport (< 2ms latency) with subnet broadcast & direct unicast.
class PartyLanAccelerator {
  static const int defaultPort = 45454;
  static const int maxClockSkewMs = 10000;
  /// Measured clock offset (`senderEpochMs - localEpochMs`) applied during LAN packet checks (M8).
  static int peerClockOffsetMs = 0;
  /// Host-side per-joiner clock offsets (`joinerEpochMs - hostEpochMs`) measured via ntp_ping (D6).
  static final Map<String, int> peerClockOffsets = {};
  static const int _maxSeenSignatures = 512;
  static final LinkedHashSet<String> _seenPacketSigs = LinkedHashSet<String>();
  static RawDatagramSocket? _socket;
  static Timer? _hostBeaconTimer;
  static Timer? _joinerProbeTimer;
  static Timer? _activityWatchdogTimer;
  static InternetAddress? _discoveredHostAddress;
  static int _discoveredHostPort = defaultPort;
  static String? _currentPartyCode;
  static String? _selfClientId;
  static String? _roomToken;
  static bool _isHost = false;
  static int _lastLanActivityEpochMs = 0;
  static final Set<InternetAddress> _broadcastAddresses = {InternetAddress('255.255.255.255')};

  /// Known registered joiners on the host (senderId -> LanJoinerPeer)
  static final Map<String, LanJoinerPeer> _registeredJoiners = {};

  /// Whether direct local Wi-Fi peer transport is actively receiving events
  static final ValueNotifier<bool> isLanActiveNotifier = ValueNotifier<bool>(false);

  /// Last UDP bind failure message (null when LAN socket bound cleanly).
  static final ValueNotifier<String?> lanBindErrorNotifier = ValueNotifier<String?>(null);

  // Callbacks hooked into PartySyncCoordinator
  static void Function(Map<String, dynamic> payload, InternetAddress senderAddress, int senderPort)? onNtpPingReceived;
  static void Function(Map<String, dynamic> payload)? onNtpPongReceived;
  static void Function(String event, Map<String, dynamic> payload)? onSyncEventReceived;

  /// Refreshes local subnet broadcast addresses using native Wi-Fi subnet mask, hotspot subnets, and network interfaces
  static Future<void> _refreshBroadcastAddresses() => _refreshBroadcastAddressesImpl();

  /// Returns active non-loopback local IPv4 addresses
  static Future<List<String>> getLocalIpAddresses() => _getLocalIpAddressesImpl();

  static bool isReplaySignature(String sig) {
    if (_seenPacketSigs.contains(sig)) return true;
    _seenPacketSigs.add(sig);
    while (_seenPacketSigs.length > _maxSeenSignatures) {
      _seenPacketSigs.remove(_seenPacketSigs.first);
    }
    return false;
  }

  @visibleForTesting
  static void clearReplayCacheForTest() => _seenPacketSigs.clear();

  /// Registers a known peer LAN address from cloud handshake
  /// (Does not activate LAN flag until a verified UDP packet arrives)
  static void registerPeerAddress(String peerId, String ipAddress, int port) {
    if (_registeredJoiners.containsKey(peerId) && isLanActiveNotifier.value) {
      return;
    }
    try {
      _registeredJoiners[peerId] = LanJoinerPeer(
        id: peerId,
        address: InternetAddress(ipAddress),
        port: port,
        lastSeen: DateTime.now(),
      );
    } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
  }

  /// Registers the discovered host LAN address from cloud handshake
  /// (Does not activate LAN flag until a verified UDP packet arrives)
  static void registerHostAddress(String ipAddress, int port) {
    if (_discoveredHostAddress != null && isLanActiveNotifier.value) {
      return;
    }
    try {
      _discoveredHostAddress = InternetAddress(ipAddress);
      _discoveredHostPort = port;
    } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
  }

  /// Starts Host LAN socket on local Wi-Fi network
  static Future<void> startHost(String partyCode, {String? clientId, String? roomToken}) async {
    if (kIsWeb) return;
    await stop();

    _currentPartyCode = partyCode;
    _selfClientId = clientId;
    _roomToken = (roomToken != null && roomToken.isNotEmpty) ? roomToken : null;
    _isHost = true;
    _registeredJoiners.clear();
    await _refreshBroadcastAddresses();

    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        defaultPort,
        reuseAddress: true,
        reusePort: false,
      );
      _socket?.broadcastEnabled = true;
      AppLogger.log('PartyLanAccelerator', 'Host UDP socket bound on port $defaultPort for party $partyCode');

      _socket?.listen(
        (RawSocketEvent event) {
          if (event == RawSocketEvent.read) {
            final datagram = _socket?.receive();
            if (datagram != null) {
              _handleIncomingDatagram(datagram);
            }
          }
        },
        onError: (e) {
          AppLogger.log('PartyLanAccelerator', 'Host socket error: $e');
        },
      );

      // Broadcast beacon every 2.5s so joining phones on the same Wi-Fi instantly discover host
      _hostBeaconTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
        sendBroadcast('host_beacon', {
          'code': _currentPartyCode,
          'port': defaultPort,
          'timestamp': DateTime.now().millisecondsSinceEpoch,
        });

        // Prune stale joiners inactive for > 10s
        final now = DateTime.now();
        _registeredJoiners.removeWhere((_, peer) => now.difference(peer.lastSeen).inSeconds > 10);
      });

      _startActivityWatchdog();
    } catch (e) {
      AppLogger.log('PartyLanAccelerator', 'Host start notice (cellular or firewall): $e');
      isLanActiveNotifier.value = false;
      lanBindErrorNotifier.value = 'LAN unavailable (cloud sync active)';
    }
  }

  /// Starts Joiner LAN listener on local Wi-Fi network
  static Future<void> startJoiner(String partyCode, {String? clientId, String? roomToken}) async {
    if (kIsWeb) return;
    await stop();

    _currentPartyCode = partyCode;
    _selfClientId = clientId;
    _roomToken = (roomToken != null && roomToken.isNotEmpty) ? roomToken : null;
    _isHost = false;
    await _refreshBroadcastAddresses();

    try {
      try {
        _socket = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          defaultPort,
          reuseAddress: true,
        );
      } catch (_) {
        _socket = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          0, // Ephemeral fallback port
          reuseAddress: true,
        );
      }
      _socket?.broadcastEnabled = true;
      AppLogger.log('PartyLanAccelerator', 'Joiner UDP socket bound for party $partyCode');

      _socket?.listen(
        (RawSocketEvent event) {
          if (event == RawSocketEvent.read) {
            final datagram = _socket?.receive();
            if (datagram != null) {
              _handleIncomingDatagram(datagram);
            }
          }
        },
        onError: (e) {
          AppLogger.log('PartyLanAccelerator', 'Joiner socket error: $e');
        },
      );

      // Aggressive initial probe (every 350ms for first ~3s) for sub-second LAN discovery
      int probeCount = 0;
      _sendJoinerProbe();
      _joinerProbeTimer?.cancel();
      _joinerProbeTimer = Timer.periodic(const Duration(milliseconds: 350), (timer) {
        probeCount++;
        _sendJoinerProbe();
        if (probeCount >= 8 || _discoveredHostAddress != null) {
          timer.cancel();
          // Settle into steady-state background probe
          _joinerProbeTimer = Timer.periodic(const Duration(milliseconds: 3000), (_) {
            _sendJoinerProbe();
          });
        }
      });

      _startActivityWatchdog();
    } catch (e) {
      AppLogger.log('PartyLanAccelerator', 'Joiner start notice: $e');
      isLanActiveNotifier.value = false;
      lanBindErrorNotifier.value = 'LAN unavailable (cloud sync active)';
    }
  }

  /// Constant-time string comparison to prevent timing side-channels.
  static bool constantTimeEquals(String? a, String? b) => _constantTimeEqualsImpl(a, b);

  /// Computes deterministic HMAC-SHA256 signature over partyCode, event, timestamp, and canonical payload.
  static String computePacketSignature(
    String partyCode,
    String event,
    int ts,
    Map<String, dynamic> payload,
    String roomToken,
  ) =>
      _computePacketSignatureImpl(partyCode, event, ts, payload, roomToken);

  /// Verifies incoming LAN packet room token signature and replay timestamp window.
  static bool verifyIncomingPacket(
    Map<String, dynamic> json, {
    required String expectedCode,
    required String? expectedRoomToken,
    int? nowEpochMs,
  }) =>
      _verifyIncomingPacketImpl(
        json,
        expectedCode: expectedCode,
        expectedRoomToken: expectedRoomToken,
        nowEpochMs: nowEpochMs,
      );

  static String _encodePacket(String event, Map<String, dynamic> payload) =>
      _encodeLanPacketImpl(event, payload);

  static void _sendJoinerProbe() {
    final payload = {
      'code': _currentPartyCode,
      'senderId': _selfClientId,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    };
    sendBroadcast('joiner_probe', payload);
    // Direct hotspot gateway probe: if joiner is connected to personal hotspot, host is at 192.168.43.1 or 192.168.49.1
    try {
      final message = _encodePacket('joiner_probe', payload);
      final bytes = utf8.encode(message);
      _socket?.send(bytes, InternetAddress('192.168.43.1'), defaultPort);
      _socket?.send(bytes, InternetAddress('192.168.49.1'), defaultPort);
    } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
  }

  static void _startActivityWatchdog() {
    _activityWatchdogTimer?.cancel();
    _activityWatchdogTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (_lastLanActivityEpochMs == 0 || (now - _lastLanActivityEpochMs > 5000)) {
        if (isLanActiveNotifier.value) {
          isLanActiveNotifier.value = false;
        }
      }
    });
  }

  static void _recordLanActivity() {
    _lastLanActivityEpochMs = DateTime.now().millisecondsSinceEpoch;
    if (!isLanActiveNotifier.value) {
      isLanActiveNotifier.value = true;
    }
  }

  /// Sends a broadcast UDP packet to all devices on the local subnet (255.255.255.255 & directed subnets)
  static void sendBroadcast(String event, Map<String, dynamic> payload) {
    if (_socket == null || _currentPartyCode == null) return;
    try {
      final message = _encodePacket(event, payload);
      final bytes = utf8.encode(message);
      for (final bcast in _broadcastAddresses) {
        try {
          _socket?.send(bytes, bcast, defaultPort);
        } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
      }
    } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
  }

  /// Sends synchronization event via direct UNICAST to all registered joiners,
  /// plus a subnet broadcast fallback.
  static void sendSyncEvent(String event, Map<String, dynamic> payload) {
    if (_socket == null || _currentPartyCode == null) return;
    try {
      final message = _encodePacket(event, payload);
      final bytes = utf8.encode(message);

      // 1. Direct unicast to every registered joiner
      if (_isHost) {
        for (final peer in _registeredJoiners.values) {
          try {
            _socket?.send(bytes, peer.address, peer.port);
          } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
        }
      }

      // 2. Directed subnet broadcast fallback
      for (final bcast in _broadcastAddresses) {
        try {
          _socket?.send(bytes, bcast, defaultPort);
        } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
      }
    } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
  }

  /// Sends direct UDP datagram to discovered host or specific peer
  static void sendDirect(String event, Map<String, dynamic> payload, {InternetAddress? targetAddress, int? targetPort}) {
    if (_socket == null || _currentPartyCode == null) return;
    final dest = targetAddress ?? _discoveredHostAddress;
    final destPort = targetPort ?? _discoveredHostPort;
    if (dest == null) {
      sendBroadcast(event, payload);
      return;
    }
    try {
      final message = _encodePacket(event, payload);
      final bytes = utf8.encode(message);
      _socket?.send(bytes, dest, destPort);
    } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
  }

  /// Sends an NTP ping directly to the host over LAN
  static void sendLanNtpPing(int t0, String senderId, {bool isRolling = false}) {
    sendDirect('ntp_ping', {
      't0': t0,
      'senderId': senderId,
      'isRolling': isRolling,
    });
  }

  /// Sends an NTP pong directly back to the pinging joiner over LAN
  static void sendLanNtpPong(int t0, int t1, int t2, String recipientId, InternetAddress joinerAddress, int joinerPort, {bool isRolling = false}) {
    sendDirect(
      'ntp_pong',
      {
        't0': t0,
        't1': t1,
        't2': t2,
        'recipientId': recipientId,
        'isRolling': isRolling,
      },
      targetAddress: joinerAddress,
      targetPort: joinerPort,
    );
  }

  static void _handleIncomingDatagram(Datagram datagram) =>
      _handleIncomingDatagramImpl(datagram);

  /// Stops LAN accelerator socket and timers
  static Future<void> stop() async {
    _hostBeaconTimer?.cancel();
    _hostBeaconTimer = null;
    _joinerProbeTimer?.cancel();
    _joinerProbeTimer = null;
    _activityWatchdogTimer?.cancel();
    _activityWatchdogTimer = null;
    _discoveredHostAddress = null;
    _currentPartyCode = null;
    _selfClientId = null;
    _roomToken = null;
    _isHost = false;
    _seenPacketSigs.clear();
    _lastLanActivityEpochMs = 0;
    _registeredJoiners.clear();
    isLanActiveNotifier.value = false;
    lanBindErrorNotifier.value = null;

    if (_socket != null) {
      try {
        _socket?.close();
      } catch (e) {
      AppLogger.debug('PartyLanAccelerator', 'Handled exception: $e');
    }
      _socket = null;
    }
  }
}
