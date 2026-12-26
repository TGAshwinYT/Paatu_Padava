import 'package:flutter/material.dart';
import '../../../logic/acoustic_chirp_calibrator.dart';
import '../../../logic/party_sync_profile.dart';
import '../../../platform/party_acoustic_platform.dart';
import '../../../services/party/party_speaker_role.dart';
import '../../../services/party/party_sync_coordinator.dart';
import '../../theme/app_theme.dart';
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
  Map<String, SpeakerRole> _roles = const {};
  String? _statusMessage;
  bool _calibrating = false;
  bool _sweeping = false;

  void _autoAssign(List<PeerDeviceInfo> peers) {
    final next = PartySpeakerRoles.autoAssign(peers.map((p) => p.id).toList());
    PartySyncCoordinator.broadcastSpeakerRoles(next);
    setState(() {
      _roles = next;
      _statusMessage = 'Assigned roles for ${peers.length} phone(s).';
    });
  }

  void _assignRole(String peerId, SpeakerRole role) {
    if (!PartySyncCoordinator.isHost) return;
    final next = Map<String, SpeakerRole>.from(_roles)..[peerId] = role;
    PartySyncCoordinator.broadcastSpeakerRoles(next);
    setState(() {
      _roles = next;
      _statusMessage = 'Updated role to ${PartySpeakerRoles.specFor(role).label}.';
    });
  }

  Future<void> _playCornerSweep(List<PeerDeviceInfo> peers) async {
    if (_sweeping || peers.isEmpty) return;
    setState(() => _sweeping = true);
    try {
      for (final peer in peers) {
        if (!mounted) return;
        final role = _roles[peer.id] ?? SpeakerRole.all;
        final label = '${peer.deviceName} (${PartySpeakerRoles.specFor(role).label})';
        await _playTestTone(label);
        if (!mounted) return;
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    } finally {
      if (mounted) setState(() => _sweeping = false);
    }
  }

  Future<void> _playTestTone(String label) async {
    final chirp = AcousticChirpCalibrator.generateChirp();
    final playedAt = await PartyAcousticPlatform.playChirp(
      samples: chirp.map((e) => e.toDouble()).toList(growable: false),
    );
    if (!mounted) return;
    setState(() {
      _statusMessage = playedAt != null
          ? 'Played test tone for $label'
          : 'Test tone requires Android hardware audio';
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
    setState(() => _statusMessage = 'Listening for calibration chirp...');
    final ref = AcousticChirpCalibrator.generateChirp()
        .map((e) => e.toDouble())
        .toList(growable: false);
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
                          onChanged: (enabled) {
                            PartySyncCoordinator.syncProfileNotifier.value =
                                enabled
                                    ? PartySyncProfile.sameRoom
                                    : PartySyncProfile.listenTogether;
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Works best on same Wi-Fi with built-in speakers and downloaded tracks.',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12.5,
                      ),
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
                            onPressed: _sweeping ? null : () => _playCornerSweep(peers),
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
                    PartyRoomMapPreview(assignedRoles: _roles.values),
                    const SizedBox(height: 14),
                    for (final peer in peers) ...[
                      _PeerRoleTile(
                        peer: peer,
                        spec: PartySpeakerRoles.specFor(
                          _roles[peer.id] ?? SpeakerRole.all,
                        ),
                        canEditRole: PartySyncCoordinator.isHost,
                        onRoleSelected: (r) => _assignRole(peer.id, r),
                        onTestTone: () => _playTestTone(peer.deviceName),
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
        ),
      ),
    );
  }
}

class _PeerRoleTile extends StatelessWidget {
  final PeerDeviceInfo peer;
  final SpeakerRoleSpec spec;
  final bool canEditRole;
  final ValueChanged<SpeakerRole> onRoleSelected;
  final VoidCallback onTestTone;

  const _PeerRoleTile({
    required this.peer,
    required this.spec,
    required this.canEditRole,
    required this.onRoleSelected,
    required this.onTestTone,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  peer.deviceName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textWhite,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${spec.label} • ${spec.placementHint}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          if (canEditRole)
            PopupMenuButton<SpeakerRole>(
              tooltip: 'Assign corner role',
              color: AppColors.surfaceElevated,
              icon: const Icon(
                Icons.edit_location_alt_rounded,
                color: AppColors.textSecondary,
                size: 20,
              ),
              onSelected: onRoleSelected,
              itemBuilder: (_) => [
                for (final role in SpeakerRole.values)
                  PopupMenuItem<SpeakerRole>(
                    value: role,
                    child: Text(
                      PartySpeakerRoles.specFor(role).label,
                      style: const TextStyle(color: AppColors.textWhite),
                    ),
                  ),
              ],
            ),
          IconButton(
            tooltip: 'Test this corner',
            icon: const Icon(
              Icons.volume_up_rounded,
              color: AppColors.electricCyan,
              size: 20,
            ),
            onPressed: onTestTone,
          ),
        ],
      ),
    );
  }
}
