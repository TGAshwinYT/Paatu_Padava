import 'package:flutter/material.dart';
import '../../../services/party/party_speaker_role.dart';
import '../../theme/app_theme.dart';

/// Compact top-down Room Map preview showing which speaker corners are active.
class PartyRoomMapPreview extends StatelessWidget {
  final Iterable<SpeakerRole> assignedRoles;

  const PartyRoomMapPreview({
    super.key,
    required this.assignedRoles,
  });

  @override
  Widget build(BuildContext context) {
    final active = assignedRoles.toSet();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceDark,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _CornerDot(label: 'FL', active: active.contains(SpeakerRole.frontLeft)),
              _CornerDot(label: 'C', active: active.contains(SpeakerRole.center)),
              _CornerDot(label: 'FR', active: active.contains(SpeakerRole.frontRight)),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.person_rounded,
                size: 20,
                color: AppColors.textSecondary.withValues(alpha: 0.9),
              ),
              const SizedBox(width: 6),
              const Text(
                'Listener',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _CornerDot(label: 'RL', active: active.contains(SpeakerRole.rearLeft)),
              const SizedBox(width: 36),
              _CornerDot(label: 'RR', active: active.contains(SpeakerRole.rearRight)),
            ],
          ),
        ],
      ),
    );
  }
}

class _CornerDot extends StatelessWidget {
  final String label;
  final bool active;

  const _CornerDot({required this.label, required this.active});

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      width: 38,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: active
            ? AppColors.electricCyan.withValues(alpha: 0.22)
            : AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: active ? AppColors.electricCyan : AppColors.surfaceBorder,
          width: active ? 1.5 : 1.0,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: active ? AppColors.electricCyan : AppColors.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
