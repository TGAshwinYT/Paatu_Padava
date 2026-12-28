import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../services/platform/app_update_service.dart';
import '../theme/app_theme.dart';

class UpdateAvailableDialog extends StatelessWidget {
  final AppUpdateInfo info;

  const UpdateAvailableDialog({super.key, required this.info});

  static Future<void> show(BuildContext context, AppUpdateInfo info) {
    return showDialog<void>(
      context: context,
      barrierDismissible: !info.forceUpdate,
      builder: (_) => PopScope(
        canPop: !info.forceUpdate,
        child: UpdateAvailableDialog(info: info),
      ),
    );
  }

  Future<Uri?> _resolveRedirect(Uri uri) async {
    final client = http.Client();
    try {
      final req = http.Request('GET', uri)..followRedirects = false;
      final res = await client.send(req).timeout(const Duration(seconds: 4));
      if (res.statusCode >= 300 && res.statusCode < 400) {
        final loc = res.headers['location']?.trim() ?? '';
        return loc.isNotEmpty ? Uri.tryParse(loc) : null;
      }
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return uri;
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  Future<void> _openDownload(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final candidates = [
      info.downloadUrl.trim(),
      if (info.fallbackDownloadUrl.trim().isNotEmpty) info.fallbackDownloadUrl.trim(),
    ].where((u) => u.isNotEmpty).toList();
    if (candidates.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Download link is unavailable right now.')),
      );
      return;
    }
    for (final raw in candidates) {
      final uri = Uri.tryParse(raw);
      if (uri == null) continue;
      final target = await _resolveRedirect(uri) ?? (candidates.length == 1 ? uri : null);
      if (target != null && await launchUrl(target, mode: LaunchMode.externalApplication)) return;
    }
    messenger.showSnackBar(
      const SnackBar(content: Text('Could not open download link.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sizeLabel = info.formattedSize;
    final buildSuffix = info.latestBuild > 0 ? ' (${info.latestBuild})' : '';
    final currBuildSuffix = info.currentBuild.isNotEmpty ? ' (${info.currentBuild})' : '';

    return AlertDialog(
      backgroundColor: AppColors.surfaceElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: (info.forceUpdate ? Colors.amber : AppColors.neonViolet).withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              info.forceUpdate ? Icons.system_update_rounded : Icons.new_releases_rounded,
              color: info.forceUpdate ? Colors.amber : AppColors.electricCyan,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              info.forceUpdate ? 'Update Required' : 'Update Available',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.5,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.bgDark,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.surfaceBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'v${info.currentVersion}$currBuildSuffix  →  v${info.latestVersion}$buildSuffix',
                      style: const TextStyle(
                        color: AppColors.electricCyan,
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                    if (sizeLabel.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Download size: $sizeLabel',
                        style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              ),
              if (info.forceUpdate) ...[
                const SizedBox(height: 12),
                const Text(
                  'This version is no longer supported. Please update to keep streaming without issues.',
                  style: TextStyle(color: Colors.amberAccent, fontSize: 12.5, height: 1.35),
                ),
              ],
              if (info.changelog.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text(
                  "What's New",
                  style: TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                ...info.changelog.map((line) {
                  final isVersionHeader = line.startsWith('[') && line.endsWith(']');
                  if (isVersionHeader) {
                    return Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 4),
                      child: Text(
                        line,
                        style: const TextStyle(
                          color: AppColors.neonViolet,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    );
                  }
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('•  ', style: TextStyle(color: AppColors.electricCyan, fontSize: 13)),
                        Expanded(
                          child: Text(
                            line,
                            style: const TextStyle(color: AppColors.textSecondary, fontSize: 12.5, height: 1.35),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (!info.forceUpdate) ...[
          TextButton(
            onPressed: () async {
              await AppUpdateService.skipVersion(info.tagName);
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Skip', style: TextStyle(color: AppColors.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Later', style: TextStyle(color: Colors.white70)),
          ),
        ],
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.neonViolet,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          icon: const Icon(Icons.download_rounded, size: 18),
          label: const Text('Update Now', style: TextStyle(fontWeight: FontWeight.bold)),
          onPressed: () => _openDownload(context),
        ),
      ],
    );
  }
}
