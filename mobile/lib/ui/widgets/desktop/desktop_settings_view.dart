import 'package:flutter/material.dart';
import '../../screens/settings/appearance_settings_screen.dart';
import '../../screens/settings/audio_quality_settings_screen.dart';
import '../../screens/settings/downloads_settings_screen.dart';
import '../../screens/settings/equalizer_settings_screen.dart';
import '../../screens/settings/home_settings_screen.dart';
import '../../screens/settings/party_sync_settings_screen.dart';
import '../../screens/settings/storage_settings_screen.dart';
import '../../theme/app_theme.dart';

/// Two-column native desktop Settings view:
/// Left: category navigation rail. Right: active settings pane.
class DesktopSettingsView extends StatefulWidget {
  const DesktopSettingsView({super.key});

  @override
  State<DesktopSettingsView> createState() => _DesktopSettingsViewState();
}

class _DesktopSettingsViewState extends State<DesktopSettingsView> {
  int _selected = 0;

  static const _items = <_SettingsTab>[
    _SettingsTab(Icons.graphic_eq_rounded, 'Audio Quality'),
    _SettingsTab(Icons.equalizer_rounded, 'Equalizer & DSP'),
    _SettingsTab(Icons.download_rounded, 'Downloads'),
    _SettingsTab(Icons.storage_rounded, 'Storage & Cache'),
    _SettingsTab(Icons.palette_rounded, 'Appearance'),
    _SettingsTab(Icons.home_rounded, 'Home Feed'),
    _SettingsTab(Icons.groups_rounded, 'Party Sync'),
  ];

  Widget _buildPane() {
    switch (_selected) {
      case 0:
        return const AudioQualitySettingsScreen();
      case 1:
        return const EqualizerSettingsScreen();
      case 2:
        return const DownloadsSettingsScreen();
      case 3:
        return const StorageSettingsScreen();
      case 4:
        return const AppearanceSettingsScreen();
      case 5:
        return const HomeSettingsScreen();
      case 6:
        return const PartySyncSettingsScreen();
      default:
        return const AudioQualitySettingsScreen();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Row(
        children: [
          Container(
            width: 240,
            decoration: BoxDecoration(
              color: AppColors.surfaceDark,
              border: Border(
                right: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
              ),
            ),
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 10),
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(12, 0, 12, 14),
                  child: Text(
                    'Settings',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                for (int i = 0; i < _items.length; i++)
                  _SettingsNavTile(
                    icon: _items[i].icon,
                    label: _items[i].label,
                    selected: _selected == i,
                    onTap: () => setState(() => _selected = i),
                  ),
              ],
            ),
          ),
          Expanded(
            child: KeyedSubtree(
              key: ValueKey(_selected),
              child: _buildPane(),
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsTab {
  final IconData icon;
  final String label;
  const _SettingsTab(this.icon, this.label);
}

class _SettingsNavTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SettingsNavTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected
            ? AppColors.neonViolet.withValues(alpha: 0.18)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: selected ? AppColors.electricCyan : Colors.white60,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? Colors.white : Colors.white70,
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
