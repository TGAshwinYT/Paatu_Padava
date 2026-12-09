import 'package:flutter/material.dart';
import '../../services/party/party_sync_coordinator.dart';
import '../theme/app_theme.dart';
import 'party/party_active_session_view.dart';
import 'party/party_latency_sliders.dart';
import 'party/party_lobby_card.dart';

class PartyModeSheet extends StatefulWidget {
  const PartyModeSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => const PartyModeSheet(),
    );
  }

  @override
  State<PartyModeSheet> createState() => _PartyModeSheetState();
}

class _PartyModeSheetState extends State<PartyModeSheet> {
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _pinController = TextEditingController();
  bool _isJoining = false;

  @override
  void dispose() {
    _codeController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _handleStartParty() async {
    final code = await PartySyncCoordinator.startParty();
    if (code == null && mounted) {
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not start party session. Check internet connection.'),
          duration: Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  Future<void> _handleJoinParty() async {
    final code = _codeController.text.trim();
    final pin = _pinController.text.trim();
    if (code.isEmpty) return;

    if (pin.isEmpty && !code.contains('#')) {
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter the 4-digit Room PIN (or CODE#PIN).'),
          duration: Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    setState(() => _isJoining = true);
    final success = await PartySyncCoordinator.joinParty(code, pin: pin.isNotEmpty ? pin : null);
    if (!mounted) return;
    setState(() => _isJoining = false);

    if (!success && mounted) {
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Failed to join party. Check the code and PIN and try again.'),
          duration: Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.88),
      decoration: const BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.neonViolet.withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.speaker_group_rounded, color: AppColors.neonViolet, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Listen Together (Party Mode)',
                        style: textTheme.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.bold),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        'Sub-millisecond lockstep audio sync across phones',
                        style: textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded, color: Colors.white54),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            const SizedBox(height: 20),
            ValueListenableBuilder<PartyRole>(
              valueListenable: PartySyncCoordinator.roleNotifier,
              builder: (context, role, _) {
                if (role == PartyRole.none) {
                  return PartyLobbyCard(
                    codeController: _codeController,
                    pinController: _pinController,
                    isJoining: _isJoining,
                    onStartParty: _handleStartParty,
                    onJoinParty: _handleJoinParty,
                  );
                }
                return PartyActiveSessionView(role: role);
              },
            ),
            const SizedBox(height: 24),
            const Divider(color: Colors.white12),
            const SizedBox(height: 14),
            const PartyLatencySliders(),
          ],
        ),
      ),
    );
  }
}
