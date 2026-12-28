import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import '../../core/app_config.dart';
import 'app_logger.dart';

class AppUpdateInfo {
  final String currentVersion;
  final String currentBuild;
  final String latestVersion;
  final int latestBuild;
  final String tagName;
  final String releaseName;
  final String minSupportedVersion;
  final bool updateAvailable;
  final bool forceUpdate;
  final List<String> changelog;
  final String downloadUrl;
  final String fallbackDownloadUrl;
  final String assetName;
  final int assetSizeBytes;

  const AppUpdateInfo({
    required this.currentVersion,
    required this.currentBuild,
    required this.latestVersion,
    required this.latestBuild,
    required this.tagName,
    required this.releaseName,
    required this.minSupportedVersion,
    required this.updateAvailable,
    required this.forceUpdate,
    required this.changelog,
    required this.downloadUrl,
    this.fallbackDownloadUrl = '',
    required this.assetName,
    required this.assetSizeBytes,
  });

  String get formattedSize {
    if (assetSizeBytes <= 0) return '';
    final mb = assetSizeBytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }
}

class AppUpdateService {
  static const String _boxName = 'settings';
  static const String _lastCheckKey = 'app_update_last_check_ms';
  static const String _skippedTagKey = 'app_update_skipped_tag';
  static const Duration _checkInterval = Duration(hours: 24);

  /// Parses 'v3.1.0+12', '3.0.0', or 'build-42' into `[major, minor, patch, build]`.
  static List<int> parseVersion(String raw) {
    final semver = RegExp(r'v?(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?', caseSensitive: false).firstMatch(raw.trim());
    if (semver != null) {
      return [
        int.parse(semver.group(1)!),
        int.parse(semver.group(2)!),
        int.parse(semver.group(3)!),
        semver.group(4) != null ? int.parse(semver.group(4)!) : 0,
      ];
    }
    final buildOnly = RegExp(r'build[-_]?(\d+)', caseSensitive: false).firstMatch(raw.trim());
    if (buildOnly != null) {
      return [0, 0, 0, int.parse(buildOnly.group(1)!)];
    }
    return [0, 0, 0, 0];
  }

  /// Returns `true` when [candidate] is strictly newer than [current].
  static bool isNewerVersion(
    String candidateVersion,
    String currentVersion, {
    int candidateBuild = 0,
    int currentBuild = 0,
  }) {
    final cand = parseVersion(candidateVersion);
    final curr = parseVersion(currentVersion);
    final candB = candidateBuild > 0 ? candidateBuild : cand[3];
    final currB = currentBuild > 0 ? currentBuild : curr[3];

    for (var i = 0; i < 3; i++) {
      if (cand[i] != curr[i]) return cand[i] > curr[i];
    }
    if (candB > 0 && currB > 0) return candB > currB;
    return false;
  }

  static String _currentPlatform() {
    if (kIsWeb) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isIOS) return 'ios';
    return 'android';
  }

  static Future<Box?> _openSettingsBox() async {
    try {
      if (Hive.isBoxOpen(_boxName)) return Hive.box(_boxName);
      return await Hive.openBox(_boxName);
    } catch (_) {
      return null;
    }
  }

  static Future<void> skipVersion(String tagName) async {
    final box = await _openSettingsBox();
    if (box == null) return;
    await box.put(_skippedTagKey, tagName.trim());
  }

  /// Ordered base URLs for update checks: Vercel first (when configured), HF Spaces fallback.
  static List<String> getCandidateBaseUrls({String? vercelUrl, String? hfUrl}) {
    final v = (vercelUrl ?? AppConfig.vercelUpdateBaseUrl).trim().replaceAll(RegExp(r'/+$'), '');
    final h = (hfUrl ?? AppConfig.backendUrl).trim().replaceAll(RegExp(r'/+$'), '');
    return [
      if (v.isNotEmpty) v,
      if (h.isNotEmpty && h != v) h,
    ];
  }

  static Future<http.Response?> _fetchUpdateWithFallback({
    required String currentVersion,
    required int currentBuild,
    required String platform,
    List<String>? baseUrls,
  }) async {
    final candidates = baseUrls ?? getCandidateBaseUrls();
    for (final base in candidates) {
      final uri = Uri.parse('$base/api/app-update').replace(
        queryParameters: {
          'current': currentVersion,
          'build': '$currentBuild',
          'platform': platform,
        },
      );
      try {
        final resp = await http.get(uri).timeout(const Duration(seconds: 6));
        if (resp.statusCode == 200) {
          return resp;
        }
        AppLogger.debug('AppUpdateService', 'Update check $base returned HTTP ${resp.statusCode}; trying fallback');
      } catch (e) {
        AppLogger.debug('AppUpdateService', 'Update check $base failed ($e); trying fallback');
      }
    }
    return null;
  }

  /// Checks `/api/app-update` for a newer app release (Vercel first, HF fallback).
  /// When [manual] is `false`, throttles automatic checks to once every 24h
  /// and suppresses optional updates the user previously skipped.
  static Future<AppUpdateInfo?> checkForUpdate({bool manual = false}) async {
    try {
      final box = await _openSettingsBox();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (!manual && box != null) {
        final lastMs = box.get(_lastCheckKey);
        if (lastMs is int && (nowMs - lastMs) < _checkInterval.inMilliseconds) {
          return null;
        }
      }

      final pkg = await PackageInfo.fromPlatform();
      final currentVersion = pkg.version.trim();
      final currentBuild = int.tryParse(pkg.buildNumber.trim()) ?? 0;
      final platform = _currentPlatform();

      final response = await _fetchUpdateWithFallback(
        currentVersion: currentVersion,
        currentBuild: currentBuild,
        platform: platform,
      );
      if (response == null) return null;
      if (box != null) {
        await box.put(_lastCheckKey, nowMs);
      }

      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic> || data['available'] != true) {
        return null;
      }

      final latestVersion = (data['latest_version'] ?? '').toString().trim();
      final latestBuild = int.tryParse('${data['latest_build'] ?? 0}') ?? 0;
      final tagName = (data['tag_name'] ?? latestVersion).toString().trim();
      final minSupported = (data['min_supported_version'] ?? '').toString().trim();

      final serverSaysUpdate = data['update_available'] == true;
      final localSaysUpdate = isNewerVersion(
        latestVersion,
        currentVersion,
        candidateBuild: latestBuild,
        currentBuild: currentBuild,
      );
      final updateAvailable = serverSaysUpdate || localSaysUpdate;

      final forceUpdate = data['force_update'] == true ||
          (minSupported.isNotEmpty &&
              isNewerVersion(minSupported, currentVersion, currentBuild: currentBuild));

      if (!manual && !forceUpdate && box != null) {
        final skipped = (box.get(_skippedTagKey) ?? '').toString().trim();
        if (skipped.isNotEmpty && skipped == tagName) {
          return null;
        }
      }

      final rawChangelog = data['changelog'];
      final changelog = rawChangelog is List
          ? rawChangelog.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
          : const <String>[];

      final primaryDl = (data['download_url'] ?? '').toString().trim();
      final hfBase = AppConfig.backendUrl.trim().replaceAll(RegExp(r'/+$'), '');
      final hfDl = (primaryDl.isNotEmpty && hfBase.isNotEmpty && tagName.isNotEmpty)
          ? '$hfBase/api/app-update/download?platform=$platform&tag=${Uri.encodeQueryComponent(tagName)}'
          : '';
      return AppUpdateInfo(
        currentVersion: currentVersion,
        currentBuild: pkg.buildNumber.trim(),
        latestVersion: latestVersion,
        latestBuild: latestBuild,
        tagName: tagName,
        releaseName: (data['release_name'] ?? tagName).toString().trim(),
        minSupportedVersion: minSupported,
        updateAvailable: updateAvailable,
        forceUpdate: forceUpdate,
        changelog: changelog,
        downloadUrl: primaryDl,
        fallbackDownloadUrl: (hfDl.isNotEmpty && hfDl != primaryDl) ? hfDl : '',
        assetName: (data['asset_name'] ?? '').toString().trim(),
        assetSizeBytes: int.tryParse('${data['asset_size_bytes'] ?? 0}') ?? 0,
      );
    } catch (e) {
      AppLogger.debug('AppUpdateService', 'Update check skipped: $e');
      return null;
    }
  }
}
