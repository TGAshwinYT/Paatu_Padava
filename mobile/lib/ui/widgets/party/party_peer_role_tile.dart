import 'package:flutter/material.dart';
import '../../../services/party/party_speaker_role.dart';
import '../../../services/party/party_sync_coordinator.dart';
import '../../theme/app_theme.dart';

/// Displays a connected PartySync peer's assigned Room Surround corner role,
/// session delay readout + ±5 ms fine nudge, per-phone volume/mute, and
/// host-only role picker + corner test-tone button.
class PartyPeerRoleTile extends StatelessWidget {
  final PeerDeviceInfo peer;
  final SpeakerRoleSpec spec;
  final bool canEditRole;
  final int delayMs;
  final double volume;
  final bool muted;
  final ValueChanged<SpeakerRole> onRoleSelected;
  final VoidCallback onTestTone;
  final VoidCallback? onToggleMute;
  final ValueChanged<double>? onVolumeChanged;
  final ValueChanged<int>? onNudgeDelay;

  const PartyPeerRoleTile({
    super.key,
    required this.peer,
    required this.spec,
    required this.canEditRole,
    required this.delayMs,
    required this.volume,
    required this.muted,
    required this.onRoleSelected,
    required this.onTestTone,
    this.onToggleMute,
    this.onVolumeChanged,
    this.onNudgeDelay,
  });

  @override
  Widget build(BuildContext context) {
    final delayText = '${delayMs >= 0 ? "+" : ""}${delayMs}ms';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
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
                      '${spec.label} • $delayText',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.electricCyan,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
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
          if (canEditRole) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                IconButton(
                  tooltip: muted ? 'Unmute phone' : 'Mute phone',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    muted ? Icons.volume_off_rounded : Icons.volume_down_rounded,
                    color: muted ? Colors.redAccent : AppColors.textSecondary,
                    size: 18,
                  ),
                  onPressed: onToggleMute,
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 2.5,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                    ),
                    child: Slider(
                      value: muted ? 0.0 : volume.clamp(0.0, 1.0),
                      activeColor: AppColors.neonViolet,
                      inactiveColor: AppColors.surfaceBorder,
                      onChanged: onVolumeChanged,
                    ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(34, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  onPressed: onNudgeDelay == null ? null : () => onNudgeDelay!(-5),
                  child: const Text('-5', style: TextStyle(fontSize: 11)),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(34, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  onPressed: onNudgeDelay == null ? null : () => onNudgeDelay!(5),
                  child: const Text('+5', style: TextStyle(fontSize: 11)),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
