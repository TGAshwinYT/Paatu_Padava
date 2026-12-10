import 'package:flutter/material.dart';
import '../../../services/auth/auth_manager.dart';
import '../../../services/auth/supabase_service.dart';
import '../../screens/settings/appearance_settings_screen.dart';
import '../../screens/settings/audio_quality_settings_screen.dart';
import '../../screens/settings/downloads_settings_screen.dart';
import '../../screens/settings/home_settings_screen.dart';
import '../../screens/settings/party_sync_settings_screen.dart';
import '../../screens/settings/storage_settings_screen.dart';
import '../../theme/app_theme.dart';
import '../../widgets/auth_dialog.dart';

/// 2-column BloomeeTunes-style Desktop Settings view embedding all mobile settings
/// sub-screens and full Email/Password + Google PKCE authentication.
class DesktopSettingsView extends StatefulWidget {
  const DesktopSettingsView({super.key});

  @override
  State<DesktopSettingsView> createState() => _DesktopSettingsViewState();
}

class _DesktopSettingsViewState extends State<DesktopSettingsView> {
  int _selectedCategory = 0;

  static const _categories = [
    (Icons.palette_outlined, 'Appearance & Layout'),
    (Icons.graphic_eq_rounded, 'Audio & Streaming'),
    (Icons.download_done_rounded, 'Downloads & Offline'),
    (Icons.storage_rounded, 'Storage & Cache'),
    (Icons.home_outlined, 'Home Feed'),
    (Icons.speaker_group_rounded, 'Party Sync & Latency'),
    (Icons.person_outline_rounded, 'Account & Sync'),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: Row(
        children: [
          Container(
            width: 230,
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
          Expanded(child: _buildCategoryBody()),
        ],
      ),
    );
  }

  Widget _buildCategoryBody() {
    switch (_selectedCategory) {
      case 0:
        return const AppearanceSettingsScreen();
      case 1:
        return const AudioQualitySettingsScreen();
      case 2:
        return const DownloadsSettingsScreen();
      case 3:
        return const StorageSettingsScreen();
      case 4:
        return const HomeSettingsScreen();
      case 5:
        return const PartySyncSettingsScreen();
      case 6:
      default:
        final user = AuthManager.currentUser;
        return Padding(
          padding: const EdgeInsets.all(28),
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: Container(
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
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            user?.username ?? 'Guest Mode',
                            style: const TextStyle(color: AppColors.textWhite, fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            user?.email ?? 'Sign in with Email or Google to sync playlists and liked songs',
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
                          await AuthDialog.show(context);
                          if (mounted) setState(() {});
                        }
                      },
                      child: Text(user != null ? 'Sign Out' : 'Sign In'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
    }
  }
}
