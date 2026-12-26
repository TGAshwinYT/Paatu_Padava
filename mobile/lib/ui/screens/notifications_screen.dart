import 'package:flutter/material.dart';

import '../../services/platform/announcements_service.dart';
import '../../services/storage/sync_manager.dart';
import '../theme/app_theme.dart';
import '../widgets/notifications/announcement_card.dart';

/// Notifications / Activity screen combining live Cloud Sync status (with manual
/// retry) and dismissible in-app announcements pulled from Supabase.
class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  @override
  void initState() {
    super.initState();
    AnnouncementsService.refresh(force: false).then((_) {
      if (!mounted) return;
      AnnouncementsService.markAllSeen();
    });
  }

  Future<void> _onRefresh() async {
    await Future.wait([
      AnnouncementsService.refresh(force: true),
      SyncManager.syncAll(),
    ]);
    await AnnouncementsService.markAllSeen();
  }

  @override
  Widget build(BuildContext context) {
    final bottomPad = MediaQuery.paddingOf(context).bottom + 24;

    return Scaffold(
      backgroundColor: AppColors.bgDark,
      appBar: AppBar(
        backgroundColor: AppColors.bgDark,
        surfaceTintColor: Colors.transparent,
        title: const Text(
          'Notifications',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
        ),
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          color: AppColors.neonViolet,
          backgroundColor: AppColors.surfaceElevated,
          onRefresh: _onRefresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(16, 12, 16, bottomPad),
            children: [
              const _CloudSyncStatusCard(),
              const SizedBox(height: 20),
              ValueListenableBuilder<bool>(
                valueListenable: AnnouncementsService.isLoadingNotifier,
                builder: (context, isLoading, _) {
                  return ValueListenableBuilder<List<AppAnnouncement>>(
                    valueListenable: AnnouncementsService.announcementsNotifier,
                    builder: (context, items, _) {
                      if (isLoading && items.isEmpty) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 48),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: AppColors.neonViolet,
                            ),
                          ),
                        );
                      }
                      if (items.isEmpty) {
                        return const _EmptyAnnouncementsState();
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Updates & Announcements',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 10),
                          for (final item in items) ...[
                            AnnouncementCard(
                              announcement: item,
                              onDismiss: item.dismissible
                                  ? () => AnnouncementsService.dismiss(item.id)
                                  : null,
                            ),
                            const SizedBox(height: 12),
                          ],
                        ],
                      );
                    },
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CloudSyncStatusCard extends StatelessWidget {
  const _CloudSyncStatusCard();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: SyncManager.syncStatusNotifier,
      builder: (context, status, _) {
        final errorMsg = SyncManager.syncErrorNotifier.value;
        final (icon, color, title, subtitle) = switch (status) {
          SyncStatus.syncing => (
              Icons.sync_rounded,
              AppColors.electricCyan,
              'Syncing with cloud...',
              'Updating your liked songs, history, and playlists.',
            ),
          SyncStatus.synced => (
              Icons.cloud_done_rounded,
              const Color(0xFF10B981),
              'Cloud library up to date',
              'Everything is safely backed up.',
            ),
          SyncStatus.offline => (
              Icons.cloud_off_rounded,
              AppColors.textMuted,
              'Offline mode',
              'Changes are saved locally and will sync when you reconnect.',
            ),
          SyncStatus.error => (
              Icons.sync_problem_rounded,
              const Color(0xFFEF4444),
              'Cloud sync issue',
              errorMsg ?? 'Could not reach the sync service. Tap Sync now to retry.',
            ),
          SyncStatus.idle => (
              Icons.cloud_queue_rounded,
              AppColors.textMuted,
              'Cloud library ready',
              'Tap Sync now to refresh your library across devices.',
            ),
        };

        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: color.withValues(alpha: 0.32)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: status == SyncStatus.syncing
                        ? Padding(
                            padding: const EdgeInsets.all(9),
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              valueColor: AlwaysStoppedAnimation<Color>(color),
                            ),
                          )
                        : Icon(icon, size: 20, color: color),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.65),
                            fontSize: 12.5,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: status == SyncStatus.syncing
                      ? null
                      : () => SyncManager.syncAll(),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: color,
                    side: BorderSide(color: color.withValues(alpha: 0.45)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    minimumSize: const Size.fromHeight(44),
                  ),
                  icon: const Icon(Icons.sync_rounded, size: 18),
                  label: Text(
                    status == SyncStatus.syncing ? 'Syncing...' : 'Sync now',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _EmptyAnnouncementsState extends StatelessWidget {
  const _EmptyAnnouncementsState();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 36),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(
        children: [
          Icon(
            Icons.notifications_none_rounded,
            size: 36,
            color: Colors.white.withValues(alpha: 0.4),
          ),
          const SizedBox(height: 10),
          const Text(
            'You are all caught up',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'New updates and announcements will appear here.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.58),
              fontSize: 12.5,
            ),
          ),
        ],
      ),
    );
  }
}
