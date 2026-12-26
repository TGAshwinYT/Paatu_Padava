/// Physical speaker role for PartySync **Room Surround (Beta)**.
///
/// Channel mix parameters are designed for a **party-only** native audio
/// processor (never saved into user settings or `EarBalanceController`).
enum SpeakerRole {
  all,
  frontLeft,
  frontRight,
  center,
  rearLeft,
  rearRight,
}

class SpeakerRoleSpec {
  final SpeakerRole role;
  final String label;
  final String placementHint;
  final double leftGain;
  final double rightGain;

  /// Amount of stereo difference (`L - R`) mixed in for ambient rear roles.
  final double diffMix;

  /// Minimum normal-mix floor so narrow-stereo tracks stay audible on rears.
  final double fallbackFloor;

  /// Recommended high-pass cutoff (Hz) to protect small phone speakers.
  final int highPassHz;

  /// Extra ambient delay (ms) applied at start / native audio processor level.
  final int extraRearDelayMs;

  const SpeakerRoleSpec({
    required this.role,
    required this.label,
    required this.placementHint,
    required this.leftGain,
    required this.rightGain,
    this.diffMix = 0.0,
    this.fallbackFloor = 0.0,
    this.highPassHz = 120,
    this.extraRearDelayMs = 0,
  });

  Map<String, dynamic> toMap() => {
        'role': role.name,
        'leftGain': leftGain,
        'rightGain': rightGain,
        'diffMix': diffMix,
        'fallbackFloor': fallbackFloor,
        'highPassHz': highPassHz,
        'extraRearDelayMs': extraRearDelayMs,
      };
}

class PartySpeakerRoles {
  static const Map<SpeakerRole, SpeakerRoleSpec> specs = {
    SpeakerRole.all: SpeakerRoleSpec(
      role: SpeakerRole.all,
      label: 'Full Mix',
      placementHint: 'Any position (cloned playback)',
      leftGain: 1.0,
      rightGain: 1.0,
      highPassHz: 0,
    ),
    SpeakerRole.frontLeft: SpeakerRoleSpec(
      role: SpeakerRole.frontLeft,
      label: 'Front Left',
      placementHint: 'Place at front-left facing listener',
      leftGain: 1.0,
      rightGain: 0.12,
      highPassHz: 120,
    ),
    SpeakerRole.frontRight: SpeakerRoleSpec(
      role: SpeakerRole.frontRight,
      label: 'Front Right',
      placementHint: 'Place at front-right facing listener',
      leftGain: 0.12,
      rightGain: 1.0,
      highPassHz: 120,
    ),
    SpeakerRole.center: SpeakerRoleSpec(
      role: SpeakerRole.center,
      label: 'Center',
      placementHint: 'Place directly in front (quiet vocal fill)',
      leftGain: 0.55,
      rightGain: 0.55,
      highPassHz: 180,
    ),
    SpeakerRole.rearLeft: SpeakerRoleSpec(
      role: SpeakerRole.rearLeft,
      label: 'Rear Left',
      placementHint: 'Place behind listener on the left',
      leftGain: 0.35,
      rightGain: 0.0,
      diffMix: 0.75,
      fallbackFloor: 0.25,
      highPassHz: 160,
      extraRearDelayMs: 14,
    ),
    SpeakerRole.rearRight: SpeakerRoleSpec(
      role: SpeakerRole.rearRight,
      label: 'Rear Right',
      placementHint: 'Place behind listener on the right',
      leftGain: 0.0,
      rightGain: 0.35,
      diffMix: 0.75,
      fallbackFloor: 0.25,
      highPassHz: 160,
      extraRearDelayMs: 14,
    ),
  };

  static SpeakerRoleSpec specFor(SpeakerRole role) =>
      specs[role] ?? specs[SpeakerRole.all]!;

  /// Auto-assigns roles based on phone count:
  /// - 1: full mix
  /// - 2: stereo (front left, front right)
  /// - 3: stereo + rear ambience
  /// - 4: quad corners (FL, FR, RL, RR)
  /// - 5+: FL, FR, center, RL, RR (extras fall back to full mix)
  static Map<String, SpeakerRole> autoAssign(List<String> peerIds) {
    final result = <String, SpeakerRole>{};
    final n = peerIds.length;
    if (n == 0) return result;
    if (n == 1) {
      result[peerIds[0]] = SpeakerRole.all;
      return result;
    }
    if (n == 2) {
      result[peerIds[0]] = SpeakerRole.frontLeft;
      result[peerIds[1]] = SpeakerRole.frontRight;
      return result;
    }
    if (n == 3) {
      result[peerIds[0]] = SpeakerRole.frontLeft;
      result[peerIds[1]] = SpeakerRole.frontRight;
      result[peerIds[2]] = SpeakerRole.rearLeft;
      return result;
    }
    if (n == 4) {
      result[peerIds[0]] = SpeakerRole.frontLeft;
      result[peerIds[1]] = SpeakerRole.frontRight;
      result[peerIds[2]] = SpeakerRole.rearLeft;
      result[peerIds[3]] = SpeakerRole.rearRight;
      return result;
    }
    const order = [
      SpeakerRole.frontLeft,
      SpeakerRole.frontRight,
      SpeakerRole.center,
      SpeakerRole.rearLeft,
      SpeakerRole.rearRight,
    ];
    for (int i = 0; i < n; i++) {
      result[peerIds[i]] = i < order.length ? order[i] : SpeakerRole.all;
    }
    return result;
  }

  static SpeakerRole parseRole(String? raw) {
    if (raw == null || raw.isEmpty) return SpeakerRole.all;
    for (final role in SpeakerRole.values) {
      if (role.name == raw) return role;
    }
    return SpeakerRole.all;
  }

  static Map<String, dynamic> toPayload(Map<String, SpeakerRole> assignments) => {
        'mode': assignments.values.any((r) => r != SpeakerRole.all)
            ? 'surround'
            : 'clone',
        'roles': assignments.map((k, v) => MapEntry(k, v.name)),
      };

  static Map<String, SpeakerRole> fromPayload(Map<String, dynamic> payload) {
    final rawRoles = payload['roles'];
    if (rawRoles is! Map) return const {};
    final parsed = <String, SpeakerRole>{};
    rawRoles.forEach((k, v) {
      parsed[k.toString()] = parseRole(v?.toString());
    });
    return parsed;
  }
}
