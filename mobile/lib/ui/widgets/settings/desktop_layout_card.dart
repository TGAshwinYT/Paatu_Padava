import 'package:flutter/material.dart';
import '../../../platform/desktop_bootstrap.dart';
import '../../../services/storage/settings_manager.dart';
import '../../theme/app_theme.dart';

/// Desktop-only layout density selector (`Auto` / `Compact` / `Expanded`)
/// extracted from `AppearanceSettingsScreen` to keep screens modular.
class DesktopLayoutCard extends StatelessWidget {
  const DesktopLayoutCard({super.key});

  @override
  Widget build(BuildContext context) {
    if (!DesktopBootstrap.isDesktop) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'DESKTOP LAYOUT DENSITY',
          style: TextStyle(
            color: AppColors.textMuted,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.1,
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.surfaceDark,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
          ),
          child: ValueListenableBuilder<DesktopLayoutPreference>(
            valueListenable: SettingsManager.desktopLayoutPreferenceNotifier,
            builder: (context, pref, _) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Customize how sidebar and queue panels scale across display DPIs.',
                    style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<DesktopLayoutPreference>(
                    segments: const [
                      ButtonSegment(value: DesktopLayoutPreference.auto, label: Text('Auto')),
                      ButtonSegment(value: DesktopLayoutPreference.compact, label: Text('Compact')),
                      ButtonSegment(value: DesktopLayoutPreference.expanded, label: Text('Expanded')),
                    ],
                    selected: {pref},
                    onSelectionChanged: (sel) {
                      SettingsManager.setDesktopLayoutPreference(sel.first);
                    },
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
