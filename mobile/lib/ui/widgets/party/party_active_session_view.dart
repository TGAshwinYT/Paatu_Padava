import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../services/party/party_sync_coordinator.dart';
import '../../theme/app_theme.dart';
import 'party_surround_sheet.dart';

/// Active PartySync session telemetry, room code/PIN sharing, and peer list.
class PartyActiveSessionView extends StatelessWidget {
  final PartyRole role;

  const PartyActiveSessionView({super.key, required this.role});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final code = PartySyncCoordinator.partyCode ?? '';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.bgDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.electricCyan.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ValueListenableBuilder<String>(
                    valueListenable: PartySyncCoordinator.syncStatusDescription,
                    builder: (context, status, _) {
                      final isConnecting = role == PartyRole.joiner &&
                          (status.startsWith('Connecting') || status.startsWith('Searching'));
                      final badgeColor = isConnecting ? Colors.amber : AppColors.electricCyan;
                      final label = role == PartyRole.host
                          ? 'HOSTING SESSION'
                          : (isConnecting ? 'SEARCHING...' : 'CONNECTED JOINER');

                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: badgeColor.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: badgeColor.withValues(alpha: 0.45)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.sensors_rounded, color: badgeColor, size: 14),
                            const SizedBox(width: 6),
                            Text(
                              label,
                              style: textTheme.labelSmall?.copyWith(color: badgeColor, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: PartySyncCoordinator.isLanActiveNotifier,
                    builder: (context, isLan, _) {
                      final tint = isLan ? AppColors.neonViolet : AppColors.textSecondary;
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: isLan
                              ? AppColors.neonViolet.withValues(alpha: 0.2)
                              : Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isLan ? AppColors.neonViolet.withValues(alpha: 0.5) : AppColors.surfaceBorder,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(isLan ? Icons.bolt_rounded : Icons.cloud_done_rounded, color: tint, size: 13),
                            const SizedBox(width: 4),
                            Text(
                              isLan ? 'LAN (<2ms)' : 'Cloud',
                              style: textTheme.labelSmall?.copyWith(color: tint, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
              SizedBox(
                height: 40,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                    side: const BorderSide(color: Colors.redAccent),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  icon: const Icon(Icons.exit_to_app_rounded, size: 14),
                  label: const Text('Leave'),
                  onPressed: () => PartySyncCoordinator.leaveParty(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      code,
                      style: textTheme.titleLarge?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 2.0,
                      ),
                    ),
                    if (role == PartyRole.host && PartySyncCoordinator.partyPin != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppColors.neonViolet.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppColors.neonViolet.withValues(alpha: 0.45)),
                        ),
                        child: Text(
                          'PIN ${PartySyncCoordinator.partyPin}',
                          style: textTheme.labelMedium?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.2,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 44,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.neonViolet,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('Copy'),
                  onPressed: () {
                    final pin = PartySyncCoordinator.partyPin;
                    final hasPin = pin != null && pin.isNotEmpty;
                    final shareText = hasPin ? '$code#$pin' : code;
                    Clipboard.setData(ClipboardData(text: shareText));
                    ScaffoldMessenger.of(context).clearSnackBars();
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          hasPin
                              ? 'Party code & PIN copied to clipboard!'
                              : 'Party code copied to clipboard!',
                        ),
                        duration: const Duration(seconds: 2),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ValueListenableBuilder<String>(
            valueListenable: PartySyncCoordinator.syncStatusDescription,
            builder: (context, statusDesc, _) {
              return ValueListenableBuilder<int>(
                valueListenable: PartySyncCoordinator.currentDriftMsNotifier,
                builder: (context, driftMs, _) {
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            statusDesc,
                            style: textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (role == PartyRole.joiner)
                          Text(
                            'Drift: ${driftMs.abs()}ms',
                            style: textTheme.labelSmall?.copyWith(
                              color: driftMs.abs() < 50 ? AppColors.electricCyan : Colors.amberAccent,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
          const SizedBox(height: 12),
          ValueListenableBuilder<List<PeerDeviceInfo>>(
            valueListenable: PartySyncCoordinator.connectedPeersNotifier,
            builder: (context, peers, _) {
              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.02),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.surfaceBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.devices_rounded, color: AppColors.neonViolet, size: 16),
                            const SizedBox(width: 6),
                            Text(
                              'Connected Phones (${peers.length})',
                              style: textTheme.labelMedium?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        if (peers.length == 1 && role == PartyRole.host)
                          Text(
                            'Waiting for peers...',
                            style: textTheme.labelSmall?.copyWith(color: Colors.amberAccent),
                          ),
                      ],
                    ),
                    if (peers.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ...peers.map((p) {
                        final isPeerHost = p.role.toLowerCase() == 'host';
                        final accent = isPeerHost ? AppColors.neonViolet : AppColors.electricCyan;
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Icon(
                                isPeerHost ? Icons.stars_rounded : Icons.phone_android_rounded,
                                size: 14,
                                color: accent,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  p.deviceName,
                                  style: textTheme.bodySmall?.copyWith(color: Colors.white70),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (p.rttMs > 0)
                                Text(
                                  '${p.rttMs}ms',
                                  style: textTheme.labelSmall?.copyWith(
                                    color: AppColors.electricCyan,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  p.role.toUpperCase(),
                                  style: textTheme.labelSmall?.copyWith(
                                    color: accent,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.electricCyan,
                          side: BorderSide(
                            color: AppColors.electricCyan.withValues(alpha: 0.45),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: const Icon(Icons.surround_sound_rounded, size: 18),
                        label: const Text('Room Surround (Beta)'),
                        onPressed: () {
                          showModalBottomSheet(
                            context: context,
                            isScrollControlled: true,
                            useSafeArea: true,
                            backgroundColor: AppColors.surfaceDark,
                            shape: const RoundedRectangleBorder(
                              borderRadius: BorderRadius.vertical(
                                top: Radius.circular(20),
                              ),
                            ),
                            builder: (_) => const PartySurroundSheet(),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
