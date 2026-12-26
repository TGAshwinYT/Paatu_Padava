import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../services/platform/announcements_service.dart';
import '../../theme/app_theme.dart';

/// Dismissible announcement / update / cross-promo card inside NotificationsScreen.
class AnnouncementCard extends StatelessWidget {
  final AppAnnouncement announcement;
  final VoidCallback? onDismiss;

  const AnnouncementCard({
    super.key,
    required this.announcement,
    this.onDismiss,
  });

  Color _tagColor(String tag) {
    switch (tag) {
      case 'UPDATE':
        return AppColors.electricCyan;
      case 'ALERT':
      case 'MAINTENANCE':
        return const Color(0xFFF59E0B);
      case 'NEW APP':
      case 'FEATURE':
        return AppColors.neonViolet;
      default:
        return AppColors.textMuted;
    }
  }

  IconData _tagIcon(String tag) {
    switch (tag) {
      case 'UPDATE':
        return Icons.system_update_rounded;
      case 'ALERT':
      case 'MAINTENANCE':
        return Icons.warning_amber_rounded;
      case 'NEW APP':
        return Icons.apps_rounded;
      default:
        return Icons.campaign_rounded;
    }
  }

  Future<void> _openUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return;
    if (uri.scheme != 'https' && uri.scheme != 'http') return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final accent = _tagColor(announcement.tag);
    final imageUrl = announcement.imageUrl;
    final ctaUrl = announcement.ctaUrl;
    final ctaLabel = announcement.ctaLabel;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(_tagIcon(announcement.tag), size: 16, color: accent),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  announcement.tag,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
              if (announcement.dismissible && onDismiss != null)
                IconButton(
                  onPressed: onDismiss,
                  tooltip: 'Dismiss',
                  constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            announcement.title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w700,
              height: 1.25,
            ),
          ),
          if (announcement.body.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              announcement.body,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.72),
                fontSize: 13,
                height: 1.4,
              ),
            ),
          ],
          if (imageUrl != null && imageUrl.isNotEmpty) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: CachedNetworkImage(
                  imageUrl: imageUrl,
                  fit: BoxFit.cover,
                  memCacheWidth: 720,
                  placeholder: (_, __) => Container(
                    color: Colors.white.withValues(alpha: 0.05),
                  ),
                  errorWidget: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          ],
          if (ctaUrl != null && ctaUrl.isNotEmpty) ...[
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: () => _openUrl(ctaUrl),
              style: FilledButton.styleFrom(
                backgroundColor: accent.withValues(alpha: 0.16),
                foregroundColor: accent,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: Text(
                (ctaLabel != null && ctaLabel.isNotEmpty)
                    ? ctaLabel
                    : 'View details',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
