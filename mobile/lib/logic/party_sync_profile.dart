import 'dart:math';

/// Sync tightness profile for PartySync sessions.
///
/// Keeps ordinary [listenTogether] playback smooth and forgiving while letting
/// [sameRoom] sessions opt into tighter correction aimed at <= 10 ms on LAN.
enum PartySyncProfile {
  /// Standard cloned playback (40 ms LAN / 60-110 ms cloud, +15 ms hysteresis, 2-sample gate).
  listenTogether,

  /// Tight same-room alignment (10 ms LAN deadband, +3 ms hysteresis, 1-sample reaction,
  /// faster ±2.5% catch-up for small errors).
  sameRoom,
}

extension PartySyncProfileConfig on PartySyncProfile {
  int deadbandMs({required int rttMs, bool isLan = false}) {
    switch (this) {
      case PartySyncProfile.sameRoom:
        return isLan ? 10 : max(20, min(60, (rttMs * 0.25).round()));
      case PartySyncProfile.listenTogether:
        return isLan ? 40 : max(60, min(110, (rttMs * 0.4).round()));
    }
  }

  int get hysteresisMs => this == PartySyncProfile.sameRoom ? 3 : 15;

  int get minConsecutiveSamples => this == PartySyncProfile.sameRoom ? 1 : 2;

  double get smallDriftSpeedDelta =>
      this == PartySyncProfile.sameRoom ? 0.025 : 0.008;
}

/// Validates a joiner's `peer_ready` ACK for `sameRoom` local-file gating and
/// PS4 source/duration agreement. Returns a user-facing warning string or null.
String? validatePeerReadyPayload({
  required PartySyncProfile profile,
  required Map<String, dynamic> payload,
  required String? hostSource,
  required int hostDurationSec,
}) {
  if (profile == PartySyncProfile.sameRoom && payload['hasLocalFile'] != true) {
    return 'Download track on all phones for Same Room sync';
  }
  final peerSource = payload['source']?.toString();
  final peerDuration = (payload['durationSec'] as num?)?.toInt();
  if (peerDuration != null && peerDuration > 0 && hostDurationSec > 0) {
    final durationDiff = (peerDuration - hostDurationSec).abs();
    final sourceMismatch = peerSource != null &&
        peerSource.isNotEmpty &&
        hostSource != null &&
        hostSource.isNotEmpty &&
        peerSource.toLowerCase() != hostSource.toLowerCase();
    if (durationDiff > 2 || sourceMismatch) {
      return 'Track version mismatch detected on a speaker';
    }
  }
  return null;
}
