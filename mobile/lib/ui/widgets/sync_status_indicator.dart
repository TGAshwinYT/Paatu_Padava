import 'package:flutter/material.dart';
import '../../services/platform/announcements_service.dart';
import '../../services/storage/sync_manager.dart';
import '../screens/notifications_screen.dart';

/// Combined header Bell + Cloud Sync status button.
///
/// Shows live sync activity while syncing, a red alert tint on sync errors,
/// and an unread dot when new announcements are available. Tapping opens
/// [NotificationsScreen] containing the Cloud Sync card (with retry) and inbox.
class SyncStatusIndicator extends StatelessWidget {
  final bool showLabel;

  const SyncStatusIndicator({super.key, this.showLabel = false});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: SyncManager.syncStatusNotifier,
      builder: (context, status, _) {
        return ValueListenableBuilder<int>(
          valueListenable: AnnouncementsService.unreadCountNotifier,
          builder: (context, unreadCount, _) {
            final (icon, color, tooltip, label) = switch (status) {
              SyncStatus.syncing => (
                  Icons.sync_rounded,
                  const Color(0xFF06B6D4),
                  'Syncing with cloud — tap to view activity',
                  'Syncing...',
                ),
              SyncStatus.synced => (
                  unreadCount > 0
                      ? Icons.notifications_active_rounded
                      : Icons.notifications_none_rounded,
                  unreadCount > 0
                      ? const Color(0xFFA855F7)
                      : const Color(0xFF10B981),
                  unreadCount > 0
                      ? '$unreadCount new notification${unreadCount == 1 ? '' : 's'}'
                      : 'Notifications & sync status',
                  'Synced',
                ),
              SyncStatus.offline => (
                  Icons.notifications_none_rounded,
                  const Color(0xFF9CA3AF),
                  'Offline — tap to view notifications',
                  'Offline',
                ),
              SyncStatus.error => (
                  Icons.notifications_none_rounded,
                  const Color(0xFFEF4444),
                  SyncManager.syncErrorNotifier.value != null
                      ? '${SyncManager.syncErrorNotifier.value!} Tap to view.'
                      : 'Cloud sync issue. Tap to view.',
                  'Sync Error',
                ),
              SyncStatus.idle => (
                  unreadCount > 0
                      ? Icons.notifications_active_rounded
                      : Icons.notifications_none_rounded,
                  unreadCount > 0
                      ? const Color(0xFFA855F7)
                      : const Color(0xFF9CA3AF),
                  unreadCount > 0
                      ? '$unreadCount new notification${unreadCount == 1 ? '' : 's'}'
                      : 'Notifications & sync status',
                  'Ready',
                ),
            };

            final showDot =
                status == SyncStatus.error || (unreadCount > 0 && status != SyncStatus.syncing);
            final dotColor = status == SyncStatus.error
                ? const Color(0xFFEF4444)
                : const Color(0xFF06B6D4);

            return Tooltip(
              message: tooltip,
              child: InkWell(
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const NotificationsScreen(),
                    ),
                  );
                },
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: showLabel ? 8 : 6,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: color.withValues(alpha: 0.3),
                      width: 1,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          if (status == SyncStatus.syncing)
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(color),
                              ),
                            )
                          else
                            Icon(icon, size: 15, color: color),
                          if (showDot)
                            Positioned(
                              top: -2,
                              right: -2,
                              child: Container(
                                key: const ValueKey('sync_bell_badge_dot'),
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: dotColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (showLabel) ...[
                        const SizedBox(width: 4),
                        Text(
                          label,
                          style: TextStyle(
                            color: color,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
