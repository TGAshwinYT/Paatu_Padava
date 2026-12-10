import 'package:flutter/material.dart';
import '../../../services/auth/auth_manager.dart';
import '../../../services/auth/supabase_service.dart';
import '../../../services/storage/settings_manager.dart';
import '../../theme/app_theme.dart';
import '../../widgets/settings/desktop_download_path_card.dart';
import '../../widgets/settings/desktop_layout_card.dart';
import 'desktop_auth_dialog.dart';

/// 2-column BloomeeTunes-style Desktop Settings view.
class DesktopSettingsView extends StatefulWidget {
  const DesktopSettingsView({super.key});

  @override
  State<DesktopSettingsView> createState() => _DesktopSettingsViewState();
}

class _DesktopSettingsViewState extends State<DesktopSettingsView> {
  int _selectedCategory = 0;

  static const _categories = [
    (Icons.palette_outlined, 'Appearance & Layout'),
    (Icons.graphic_eq_rounded, 'Audio & Playback'),
    (Icons.download_done_rounded, 'Downloads & Storage'),
    (Icons.person_outline_rounded, 'Account & Sync'),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: Row(
        children: [
          Container(
            width: 220,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              border: Border(right: BorderSide(color: Colors.white.withValues(alpha: 0.06))),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(left: 8, bottom: 16),
                  child: Text('Settings', style: TextStyle(color: AppColors.textWhite, fontSize: 22, fontWeight: FontWeight.w800)),
                ),
                for (int i = 0; i < _categories.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: ListTile(
                      dense: true,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      selected: _selectedCategory == i,
                      selectedTileColor: AppColors.neonViolet.withValues(alpha: 0.16),
                      leading: Icon(_categories[i].$1,
                          size: 20, color: _selectedCategory == i ? AppColors.neonViolet : AppColors.textSecondary),
                      title: Text(
                        _categories[i].$2,
                        style: TextStyle(
                          color: _selectedCategory == i ? AppColors.textWhite : AppColors.textSecondary,
                          fontSize: 13,
                          fontWeight: _selectedCategory == i ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                      onTap: () => setState(() => _selectedCategory = i),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: _buildCategoryBody(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryBody() {
    switch (_selectedCategory) {
      case 0:
        return const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DesktopLayoutCard(),
          ],
        );
      case 1:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ValueListenableBuilder<String>(
              valueListenable: SettingsManager.streamingQualityNotifier,
              builder: (_, q, __) => ListTile(
                title: const Text('Streaming Quality', style: TextStyle(color: AppColors.textWhite)),
                subtitle: Text('Current: $q', style: const TextStyle(color: AppColors.textSecondary)),
                trailing: DropdownButton<String>(
                  value: q,
                  dropdownColor: AppColors.surfaceElevated,
                  style: const TextStyle(color: AppColors.textWhite),
                  items: const [
                    DropdownMenuItem(value: '320kbps', child: Text('320 kbps')),
                    DropdownMenuItem(value: '160kbps', child: Text('160 kbps')),
                    DropdownMenuItem(value: '96kbps', child: Text('96 kbps')),
                    DropdownMenuItem(value: 'auto', child: Text('Auto')),
                  ],
                  onChanged: (v) {
                    if (v != null) SettingsManager.setStreamingQuality(v);
                  },
                ),
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: SettingsManager.autoplayNotifier,
              builder: (_, val, __) => SwitchListTile(
                title: const Text('Autoplay Similar Tracks', style: TextStyle(color: AppColors.textWhite)),
                value: val,
                onChanged: SettingsManager.setAutoplay,
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: SettingsManager.volumeNormalizationNotifier,
              builder: (_, val, __) => SwitchListTile(
                title: const Text('Volume Normalization', style: TextStyle(color: AppColors.textWhite)),
                value: val,
                onChanged: SettingsManager.setVolumeNormalization,
              ),
            ),
          ],
        );
      case 2:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const DesktopDownloadPathCard(),
            const SizedBox(height: 16),
            ValueListenableBuilder<bool>(
              valueListenable: SettingsManager.downloadWifiOnlyNotifier,
              builder: (_, val, __) => SwitchListTile(
                title: const Text('Download over Wi-Fi Only', style: TextStyle(color: AppColors.textWhite)),
                value: val,
                onChanged: SettingsManager.setDownloadWifiOnly,
              ),
            ),
          ],
        );
      case 3:
      default:
        final user = AuthManager.currentUser;
        return Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppColors.surfaceDark,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
          ),
          child: Row(
            children: [
              const Icon(Icons.account_circle_rounded, size: 42, color: AppColors.neonViolet),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user?.username ?? 'Guest Mode',
                      style: const TextStyle(color: AppColors.textWhite, fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    Text(
                      user?.email ?? 'Sign in to sync playlists and liked songs',
                      style: const TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
              ElevatedButton(
                onPressed: () async {
                  if (user != null) {
                    await SupabaseService.signOut();
                    if (mounted) setState(() {});
                  } else {
                    await DesktopAuthDialog.show(context);
                    if (mounted) setState(() {});
                  }
                },
                child: Text(user != null ? 'Sign Out' : 'Sign In'),
              ),
            ],
          ),
        );
    }
  }
}
