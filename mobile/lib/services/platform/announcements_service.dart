import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../auth/supabase_service.dart';
import 'app_logger.dart';

/// Announcement card displayed inside the Notifications / Activity inbox.
class AppAnnouncement {
  final String id;
  final String tag;
  final String title;
  final String body;
  final String? imageUrl;
  final String? ctaLabel;
  final String? ctaUrl;
  final bool dismissible;
  final int priority;
  final DateTime? createdAt;

  const AppAnnouncement({
    required this.id,
    required this.tag,
    required this.title,
    this.body = '',
    this.imageUrl,
    this.ctaLabel,
    this.ctaUrl,
    this.dismissible = true,
    this.priority = 0,
    this.createdAt,
  });

  factory AppAnnouncement.fromMap(Map<String, dynamic> map) {
    final createdRaw = map['created_at']?.toString();
    return AppAnnouncement(
      id: (map['id'] ?? '').toString().trim(),
      tag: (map['tag'] ?? 'NEWS').toString().trim().toUpperCase(),
      title: (map['title'] ?? '').toString().trim(),
      body: (map['body'] ?? '').toString().trim(),
      imageUrl: _cleanNullable(map['image_url']),
      ctaLabel: _cleanNullable(map['cta_label']),
      ctaUrl: _cleanNullable(map['cta_url']),
      dismissible: map['dismissible'] != false,
      priority: int.tryParse('${map['priority'] ?? 0}') ?? 0,
      createdAt: createdRaw != null ? DateTime.tryParse(createdRaw) : null,
    );
  }

  static String? _cleanNullable(dynamic raw) {
    if (raw == null) return null;
    final trimmed = raw.toString().trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

/// Fetches public read-only announcements from Supabase `app_announcements`
/// and tracks dismissed / read IDs locally in Hive.
class AnnouncementsService {
  AnnouncementsService._();

  static const String _boxName = 'settings';
  static const String _dismissedKey = 'dismissed_announcement_ids';
  static const String _seenKey = 'seen_announcement_ids';
  static const Duration _minRefreshInterval = Duration(minutes: 10);

  static final ValueNotifier<List<AppAnnouncement>> announcementsNotifier =
      ValueNotifier<List<AppAnnouncement>>(const []);
  static final ValueNotifier<int> unreadCountNotifier = ValueNotifier<int>(0);
  static final ValueNotifier<bool> isLoadingNotifier = ValueNotifier<bool>(false);

  static DateTime? _lastFetchAt;
  static List<AppAnnouncement> _allActive = const [];

  static Future<Box?> _openBox() async {
    try {
      if (Hive.isBoxOpen(_boxName)) return Hive.box(_boxName);
      return await Hive.openBox(_boxName);
    } catch (_) {
      return null;
    }
  }

  static Future<Set<String>> _readIdSet(String key) async {
    final box = await _openBox();
    final raw = box?.get(key);
    if (raw is List) {
      return raw.map((e) => e.toString()).where((e) => e.isNotEmpty).toSet();
    }
    return <String>{};
  }

  static Future<void> _writeIdSet(String key, Set<String> ids) async {
    final box = await _openBox();
    if (box == null) return;
    await box.put(key, ids.toList());
  }

  static Future<void> refresh({bool force = false}) async {
    if (!force && _lastFetchAt != null) {
      if (DateTime.now().difference(_lastFetchAt!) < _minRefreshInterval) {
        return;
      }
    }
    final client = SupabaseService.client;
    if (!SupabaseService.isConfigured ||
        !SupabaseService.isInitialized ||
        client == null) {
      return;
    }

    isLoadingNotifier.value = true;
    try {
      final response = await client
          .from('app_announcements')
          .select(
            'id, tag, title, body, image_url, cta_label, cta_url, dismissible, priority, created_at',
          )
          .eq('is_active', true)
          .order('priority', ascending: false)
          .order('created_at', ascending: false)
          .limit(25)
          .timeout(const Duration(seconds: 6));

      _lastFetchAt = DateTime.now();
      final parsed = (response as List)
          .whereType<Map>()
          .map((row) => AppAnnouncement.fromMap(Map<String, dynamic>.from(row)))
          .where((a) => a.id.isNotEmpty && a.title.isNotEmpty)
          .toList();

      _allActive = parsed;
      await _recomputeVisible();
    } catch (e) {
      AppLogger.debug('AnnouncementsService', 'Fetch skipped: $e');
    } finally {
      isLoadingNotifier.value = false;
    }
  }

  static Future<void> _recomputeVisible() async {
    final dismissed = await _readIdSet(_dismissedKey);
    final seen = await _readIdSet(_seenKey);
    final visible = _allActive.where((a) => !dismissed.contains(a.id)).toList();
    announcementsNotifier.value = visible;
    unreadCountNotifier.value =
        visible.where((a) => !seen.contains(a.id)).length;
  }

  static Future<void> markAllSeen() async {
    final seen = await _readIdSet(_seenKey);
    var changed = false;
    for (final a in announcementsNotifier.value) {
      if (seen.add(a.id)) changed = true;
    }
    if (changed) {
      await _writeIdSet(_seenKey, seen);
    }
    unreadCountNotifier.value = 0;
  }

  static Future<void> dismiss(String id) async {
    final dismissed = await _readIdSet(_dismissedKey);
    if (dismissed.add(id)) {
      await _writeIdSet(_dismissedKey, dismissed);
    }
    final seen = await _readIdSet(_seenKey);
    if (seen.add(id)) {
      await _writeIdSet(_seenKey, seen);
    }
    await _recomputeVisible();
  }

  @visibleForTesting
  static void resetForTest({List<AppAnnouncement> items = const []}) {
    _lastFetchAt = null;
    _allActive = items;
    announcementsNotifier.value = items;
    unreadCountNotifier.value = items.length;
    isLoadingNotifier.value = false;
  }
}
