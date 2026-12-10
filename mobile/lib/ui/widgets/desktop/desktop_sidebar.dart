import 'package:flutter/material.dart';
import '../../../services/storage/playlist_manager.dart';
import '../../desktop/views/desktop_settings_view.dart';
import '../../screens/library/playlist_screen.dart';
import '../../theme/app_theme.dart';
import 'desktop_nav_controller.dart';

/// Adaptive Spotify-grade left navigation sidebar (72px compact rail or 228px full sidebar).
class DesktopSidebar extends StatelessWidget {
  final DesktopNavController navController;
  final bool isCompact;
  final VoidCallback? onToggleCollapse;

  const DesktopSidebar({
    super.key,
    required this.navController,
    required this.isCompact,
    this.onToggleCollapse,
  });

  @override
  Widget build(BuildContext context) {
    final width = isCompact ? 72.0 : 228.0;
    return RepaintBoundary(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        width: width,
        decoration: BoxDecoration(
          color: AppColors.surfaceDark,
          border: Border(
            right: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildBrandHeader(),
            const SizedBox(height: 8),
            ValueListenableBuilder<String>(
              valueListenable: navController.activeTabNotifier,
              builder: (context, activeTab, _) {
                return Column(
                  children: [
                    _SidebarTile(
                      icon: Icons.home_rounded,
                      label: 'Home',
                      selected: activeTab == 'home',
                      isCompact: isCompact,
                      onTap: () => navController.selectTab('home'),
                    ),
                    _SidebarTile(
                      icon: Icons.search_rounded,
                      label: 'Search',
                      selected: activeTab == 'search',
                      isCompact: isCompact,
                      onTap: () => navController.selectTab('search'),
                    ),
                    _SidebarTile(
                      icon: Icons.library_music_rounded,
                      label: 'Library',
                      selected: activeTab == 'library',
                      isCompact: isCompact,
                      onTap: () => navController.selectTab('library'),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      child: Divider(height: 1, color: Colors.white12),
                    ),
                    _SidebarTile(
                      icon: Icons.favorite_rounded,
                      label: 'Liked Songs',
                      selected: activeTab == 'liked',
                      isCompact: isCompact,
                      accentColor: AppColors.neonViolet,
                      onTap: () => navController.selectTab('liked'),
                    ),
                    _SidebarTile(
                      icon: Icons.download_done_rounded,
                      label: 'Downloads',
                      selected: activeTab == 'downloads',
                      isCompact: isCompact,
                      accentColor: AppColors.electricCyan,
                      onTap: () => navController.selectTab('downloads'),
                    ),
                  ],
                );
              },
            ),
            if (!isCompact) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Text(
                  'PLAYLISTS',
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.1,
                  ),
                ),
              ),
              Expanded(
                child: ValueListenableBuilder<List<UserPlaylist>>(
                  valueListenable: PlaylistManager.playlistsNotifier,
                  builder: (context, playlists, _) {
                    if (playlists.isEmpty) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        child: Text(
                          'No playlists yet',
                          style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                        ),
                      );
                    }
                    return ListView.builder(
                      itemCount: playlists.length,
                      itemExtent: 38.0,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemBuilder: (context, index) {
                        final p = playlists[index];
                        return InkWell(
                          borderRadius: BorderRadius.circular(8),
                          mouseCursor: SystemMouseCursors.click,
                          onTap: () => navController.pushRoute(
                            (_) => PlaylistScreen(
                              playlistId: p.id,
                              playlistTitle: p.title,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                p.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ] else
              const Spacer(),
            const Divider(height: 1, color: Colors.white12),
            _SidebarTile(
              icon: Icons.settings_rounded,
              label: 'Settings',
              selected: false,
              isCompact: isCompact,
              onTap: () => navController.pushRoute((_) => const DesktopSettingsView()),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _buildBrandHeader() {
    return Tooltip(
      message: isCompact ? 'Expand Sidebar' : 'Collapse Sidebar',
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        onTap: onToggleCollapse,
        child: Padding(
          padding: EdgeInsets.fromLTRB(isCompact ? 12 : 16, 16, 12, 8),
          child: Row(
            mainAxisAlignment:
                isCompact ? MainAxisAlignment.center : MainAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.asset(
                  'assets/logo.png',
                  width: 34,
                  height: 34,
                  fit: BoxFit.cover,
                ),
              ),
              if (!isCompact) ...[
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Paatu Padava',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textWhite,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final bool isCompact;
  final Color? accentColor;
  final VoidCallback onTap;

  const _SidebarTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.isCompact,
    this.accentColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final activeColor = accentColor ?? AppColors.neonViolet;
    final tile = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: Material(
        color: selected ? activeColor.withValues(alpha: 0.16) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          mouseCursor: SystemMouseCursors.click,
          onTap: onTap,
          child: SizedBox(
            height: 42,
            child: Row(
              mainAxisAlignment:
                  isCompact ? MainAxisAlignment.center : MainAxisAlignment.start,
              children: [
                if (!isCompact) const SizedBox(width: 12),
                Icon(
                  icon,
                  size: 21,
                  color: selected ? activeColor : AppColors.textSecondary,
                ),
                if (!isCompact) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? AppColors.textWhite : AppColors.textSecondary,
                        fontSize: 14,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    return isCompact ? Tooltip(message: label, child: tile) : tile;
  }
}
