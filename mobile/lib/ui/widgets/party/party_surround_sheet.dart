import 'dart:async';
import 'package:flutter/material.dart';
import '../../../logic/acoustic_chirp_calibrator.dart';
import '../../../logic/party_sync_profile.dart';
import '../../../platform/party_acoustic_platform.dart';
import '../../../services/party/party_lan_accelerator.dart';
import '../../../services/party/party_speaker_role.dart';
import '../../../services/party/party_sync_coordinator.dart';
import '../../theme/app_theme.dart';
import 'party_peer_role_tile.dart';
import 'party_room_map_preview.dart';

/// Guided setup sheet for **Room Surround (Beta)**.
///
/// Separate from ordinary Listen Together mode. Always falls back cleanly to
/// cloned playback or manual latency sliders when acoustic calibration fails.
class PartySurroundSheet extends StatefulWidget {
  const PartySurroundSheet({super.key});

  @override
  State<PartySurroundSheet> createState() => _PartySurroundSheetState();
}

class _PartySurroundSheetState extends State<PartySurroundSheet> {
  String? _statusMessage;
  bool _calibrating = false;
  bool _sweeping = false;
  int _lastMixSendMs = 0;

  void _autoAssign(List<PeerDeviceInfo> peers) {
    final next = PartySpeakerRoles.autoAssign(peers.map((p) => p.id).toList());
    PartySyncCoordinator.broadcastSpeakerRoles(next);
    setState(() {
      _statusMessage = 'Assigned roles for ${peers.length} phone(s).';
    });
  }

  void _assignRole(String peerId, SpeakerRole role) {
    if (!PartySyncCoordinator.isHost) return;
    final next =
        Map<String, SpeakerRole>.from(PartySyncCoordinator.speakerRolesNotifier.value)
          ..[peerId] = role;
    PartySyncCoordinator.broadcastSpeakerRoles(next);
    setState(() {
      _statusMessage = 'Updated role to ${PartySpeakerRoles.specFor(role).label}.';
    });
  }

  Future<void> _playCornerSweep(
    List<PeerDeviceInfo> peers,
    Map<String, SpeakerRole> roles,
  ) async {
    if (_sweeping || peers.isEmpty) return;
    setState(() => _sweeping = true);
    try {
      for (final peer in peers) {
        if (!mounted) return;
        final role = roles[peer.id] ?? SpeakerRole.all;
        final label =
            '${peer.deviceName} (${PartySpeakerRoles.specFor(role).label})';
        await _identifyPeer(peer.id, label);
        if (!mounted) return;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    } finally {
      if (mounted) setState(() => _sweeping = false);
    }
  }

  Future<void> _identifyPeer(String peerId, String label) async {
    if (PartySyncCoordinator.isHost) {
      await PartySyncCoordinator.sendIdentifySpeaker(peerId);
    } else {
      final chirp = AcousticChirpCalibrator.generateChirp();
      await PartyAcousticPlatform.playChirp(
        samples: chirp.map((e) => e.toDouble()).toList(growable: false),
      );
    }
    if (!mounted) return;
    setState(() {
      _statusMessage = 'Sent test tone to $label';
    });
  }

  Future<void> _calibrateLocal() async {
    if (_calibrating) return;
    setState(() {
      _calibrating = true;
      _statusMessage = 'Checking microphone permission...';
    });
    final granted = await PartyAcousticPlatform.hasMicPermission() ||
        await PartyAcousticPlatform.requestMicPermission();
    if (!mounted) return;
    if (!granted) {
      setState(() {
        _calibrating = false;
        _statusMessage =
            'Microphone permission denied — use manual delay sliders.';
      });
      return;
    }
    final ref = AcousticChirpCalibrator.generateChirp()
        .map((e) => e.toDouble())
        .toList(growable: false);
    final peers = PartySyncCoordinator.connectedPeersNotifier.value;
    if (PartySyncCoordinator.isHost && peers.isNotEmpty) {
      const leadMs = 1200;
      const preRollMs = 100;
      const maxSpreadMs = 8.0;
      final measured = <String, double>{};
      int rejected = 0;

      for (final peer in peers) {
        if (!mounted) return;
        setState(() => _statusMessage = 'Calibrating ${peer.deviceName}...');
        final readings = <double>[];
        for (int pass = 0; pass < 2; pass++) {
          if (!mounted) return;
          final playAtEpochMs =
              DateTime.now().millisecondsSinceEpoch + leadMs;
          unawaited(
            PartySyncCoordinator.sendIdentifySpeaker(
              peer.id,
              playAtEpochMs: playAtEpochMs,
            ),
          );
          final waitMs =
              (playAtEpochMs - preRollMs) - DateTime.now().millisecondsSinceEpoch;
          if (waitMs > 0) {
            await Future<void>.delayed(Duration(milliseconds: waitMs));
          }
          if (!mounted) return;
          final res = await PartyAcousticPlatform.calibrateWithRetry(
            referenceChirp: ref,
            isCancelled: () => !mounted,
            recordFn: () =>
                PartyAcousticPlatform.recordChirpWindow(durationMs: 600),
          );
          if (res.isValid) {
            readings.add(res.lagMs! - preRollMs);
          }
        }
        if (readings.length == 2 &&
            (readings[0] - readings[1]).abs() <= maxSpreadMs) {
          measured[peer.id] = (readings[0] + readings[1]) / 2.0;
        } else {
          rejected++;
        }
      }

      if (!mounted) return;
      if (measured.isNotEmpty) {
        final baseline = measured.values.reduce((a, b) => a < b ? a : b);
        measured.forEach((id, rawMs) {
          PartySyncCoordinator.broadcastCalibrationDelay(
            id,
            (rawMs - baseline).round(),
          );
        });
      }
      setState(() {
        _calibrating = false;
        _statusMessage = measured.isNotEmpty
            ? 'Calibrated ${measured.length}/${peers.length} phone(s) for this party'
                '${rejected > 0 ? " ($rejected rejected — retry in quieter room)" : ""}.'
            : 'Calibration rejected (inconsistent/noisy) — use manual sliders.';
      });
      return;
    }
    setState(() => _statusMessage = 'Listening for calibration chirp...');
    final res = await PartyAcousticPlatform.calibrateWithRetry(
      referenceChirp: ref,
      isCancelled: () => !mounted,
    );
    if (!mounted) return;
    setState(() {
      _calibrating = false;
      _statusMessage = res.isValid
          ? 'Calibrated delay: ${res.lagMs!.toStringAsFixed(1)} ms'
          : 'Calibration ${res.status.name} — use manual slider fallback.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: ValueListenableBuilder<PartySyncProfile>(
          valueListenable: PartySyncCoordinator.syncProfileNotifier,
          builder: (context, profile, _) {
            final isSameRoom = profile == PartySyncProfile.sameRoom;
            return ValueListenableBuilder<List<PeerDeviceInfo>>(
              valueListenable: PartySyncCoordinator.connectedPeersNotifier,
              builder: (context, peers, _) {
                return ValueListenableBuilder<Map<String, SpeakerRole>>(
                  valueListenable: PartySyncCoordinator.speakerRolesNotifier,
                  builder: (context, roles, _) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.surround_sound_rounded,
                          color: AppColors.electricCyan,
                          size: 22,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Room Surround (Beta)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textWhite,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        Switch(
                          value: isSameRoom,
                          activeColor: AppColors.electricCyan,
                          onChanged: PartySyncCoordinator.isHost
                              ? (enabled) {
                                  PartySyncCoordinator.setSyncProfile(
                                    enabled
                                        ? PartySyncProfile.sameRoom
                                        : PartySyncProfile.listenTogether,
                                  );
                                }
                              : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Works best on same Wi-Fi with built-in speakers and downloaded tracks. Keep screens on during Same Room.',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                    if (isSameRoom)
                      ValueListenableBuilder<bool>(
                        valueListenable: PartyLanAccelerator.isLanActiveNotifier,
                        builder: (_, isLan, __) {
                          if (isLan) return const SizedBox.shrink();
                          return Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(top: 10),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.amber.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: Colors.amber.withValues(alpha: 0.45),
                              ),
                            ),
                            child: const Text(
                              'Direct Wi-Fi sync unavailable — your router may block phone-to-phone traffic. Try Host Hotspot.',
                              style: TextStyle(
                                color: AppColors.textWhite,
                                fontSize: 12,
                              ),
                            ),
                          );
                        },
                      ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.neonViolet,
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
                          label: const Text('Auto-Assign'),
                          onPressed: (peers.isEmpty || !PartySyncCoordinator.isHost)
                              ? null
                              : () => _autoAssign(peers),
                        ),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.electricCyan,
                            side: const BorderSide(color: AppColors.electricCyan),
                          ),
                          icon: const Icon(Icons.mic_rounded, size: 18),
                          label: Text(_calibrating ? 'Calibrating...' : 'Calibrate'),
                          onPressed: _calibrating ? null : _calibrateLocal,
                        ),
                        if (peers.isNotEmpty)
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.textWhite,
                              side: const BorderSide(color: AppColors.surfaceBorderHighlight),
                            ),
                            icon: const Icon(Icons.surround_sound_rounded, size: 18),
                            label: Text(_sweeping ? 'Sweeping...' : 'Test Sweep'),
                            onPressed: _sweeping
                                ? null
                                : () => _playCornerSweep(peers, roles),
                          ),
                      ],
                    ),
                    if (_statusMessage != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppColors.surfaceBorder),
                        ),
                        child: Text(
                          _statusMessage!,
                          style: const TextStyle(
                            color: AppColors.textWhite,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    PartyRoomMapPreview(assignedRoles: roles.values),
                    const SizedBox(height: 14),
                    for (final peer in peers) ...[
                      PartyPeerRoleTile(
                        peer: peer,
                        spec: PartySpeakerRoles.specFor(
                          roles[peer.id] ?? SpeakerRole.all,
                        ),
                        canEditRole: PartySyncCoordinator.isHost,
                        delayMs: PartySyncCoordinator.peerCalibrationDelayMsNotifier.value[peer.id] ?? 0,
                        volume: PartySyncCoordinator.peerVolumeNotifier.value[peer.id] ?? 1.0,
                        muted: PartySyncCoordinator.peerMutedNotifier.value[peer.id] ?? false,
                        onRoleSelected: (r) => _assignRole(peer.id, r),
                        onTestTone: () => _identifyPeer(peer.id, peer.deviceName),
                        onToggleMute: () {
                          final cur = PartySyncCoordinator.peerMutedNotifier.value[peer.id] ?? false;
                          PartySyncCoordinator.broadcastPeerMix(peer.id, muted: !cur);
                          setState(() {});
                        },
                        onVolumeChanged: (v) {
                          final now = DateTime.now().millisecondsSinceEpoch;
                          if (v <= 0.001 || v >= 0.999 || now - _lastMixSendMs >= 80) {
                            _lastMixSendMs = now;
                            PartySyncCoordinator.broadcastPeerMix(peer.id, volume: v, muted: v <= 0.001);
                            setState(() {});
                          }
                        },
                        onNudgeDelay: (delta) {
                          final cur = PartySyncCoordinator.peerCalibrationDelayMsNotifier.value[peer.id] ?? 0;
                          PartySyncCoordinator.broadcastCalibrationDelay(peer.id, cur + delta);
                          setState(() {});
                        },
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (peers.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          'Join or start a PartySync session to assign speaker corners.',
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      ),
                  ],
                );
                  },
                );
              },
            );
          },
        ),
      ),
    );
  }
}
