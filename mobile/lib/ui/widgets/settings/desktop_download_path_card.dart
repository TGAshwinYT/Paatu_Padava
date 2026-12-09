import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';

/// Displays the OneDrive-safe AppData offline storage path on desktop instead of
/// Android-only Internal Storage / SD Card selectors.
class DesktopDownloadPathCard extends StatelessWidget {
  const DesktopDownloadPathCard({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: const Row(
        children: [
          Icon(Icons.folder_special_rounded, color: AppColors.electricCyan, size: 22),
          SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Desktop Offline Storage (App Data)',
                  style: TextStyle(
                    color: AppColors.textWhite,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Stored in your local Application Support folder (%APPDATA%) to avoid OneDrive file locks.',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
