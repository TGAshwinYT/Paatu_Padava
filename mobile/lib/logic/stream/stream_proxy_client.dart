import 'dart:convert';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import '../../core/app_config.dart';
import '../../services/app_logger.dart';
import '../../services/auth_manager.dart';
import '../../services/settings_manager.dart';
import 'stream_match_utils.dart';

/// Backend stream proxy and guest stream-token client for [DefaultStreamResolver].
class StreamProxyClient {
  static String? _ephemeralGuestSessionId;

  static Future<String> _getOrCreateGuestSessionId() async {
    try {
      if (Hive.isBoxOpen(SettingsManager.boxName)) {
        final box = Hive.box(SettingsManager.boxName);
        final existing = box.get('guest_session_id')?.toString();
        if (existing != null && existing.length >= 8) {
          return existing;
        }
        final generated = const Uuid().v4();
        await box.put('guest_session_id', generated);
        return generated;
      }
    } catch (e) {
      AppLogger.debug('StreamResolver', 'Guest SID box fallback: $e');
    }
    return _ephemeralGuestSessionId ??= const Uuid().v4();
  }

  static Future<String?> _mintGuestStreamToken(String base, String trackId, String sid) async {
    try {
      final tokenUri = Uri.parse('$base/api/music/stream-token');
      final res = await http
          .post(
            tokenUri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'X-Session-ID': sid,
            },
            body: jsonEncode({'song_id': trackId, 'purpose': 'stream'}),
          )
          .timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        if (data is Map && data['token'] != null) {
          return data['token'].toString();
        }
      }
    } catch (e) {
      AppLogger.debug('StreamResolver', 'Guest stream-token notice: $e');
    }
    return null;
  }

  static String? _extractStreamUrlFromResponse(http.Response res) {
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body);
    if (data is Map) {
      final u = data['url'] ?? data['audio_url'] ?? data['stream_url'];
      if (u != null && u.toString().isNotEmpty) {
        return u.toString();
      }
    }
    return null;
  }

  /// Queries backend stream proxy endpoints if direct extraction fails.
  static Future<String?> queryBackendStreamProxy(
    String trackId,
    String cleanTitle, [
    String? artist,
    Duration timeout = const Duration(seconds: 4),
  ]) async {
    final deadline = DateTime.now().add(timeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      return left.isNegative ? Duration.zero : left;
    }
    try {
      final base = AppConfig.backendUrl.replaceAll(RegExp(r'/+$'), '');
      if (base.isEmpty) return null;

      final baseQueryParams = <String, String>{
        if (cleanTitle.isNotEmpty) 'title': cleanTitle,
        if (artist != null && artist.isNotEmpty) 'artist': artist,
      };

      List<Uri> buildStreamUris({String? st, String? sid}) {
        final qp = {
          ...baseQueryParams,
          if (st != null && st.isNotEmpty) 'st': st,
          if (sid != null && sid.isNotEmpty) 'sid': sid,
        };
        return [
          Uri.parse('$base/api/music/stream/$trackId').replace(queryParameters: qp.isEmpty ? null : qp),
          Uri.parse('$base/music/stream/$trackId').replace(queryParameters: qp.isEmpty ? null : qp),
        ];
      }

      String? bearer = AuthManager.token;
      bool shouldTryGuestFallback = bearer == null || bearer.isEmpty;

      if (!shouldTryGuestFallback) {
        bool hit401 = false;
        for (final streamUri in buildStreamUris()) {
          try {
            final res = await http
                .get(streamUri, headers: {'Accept': 'application/json', 'Authorization': 'Bearer $bearer'})
                .timeout(const Duration(seconds: 4));
            final extracted = _extractStreamUrlFromResponse(res);
            if (extracted != null) return extracted;
            if (res.statusCode == 401) {
              hit401 = true;
              break;
            }
          } catch (e) {
            AppLogger.debug('StreamResolver', 'Handled exception: $e');
          }
        }

        if (hit401) {
          String? refreshed;
          try {
            refreshed = await AuthManager.silentRefresh().timeout(remaining());
          } catch (e) {
            AppLogger.debug('StreamResolver', 'Silent refresh failed: $e');
          }
          if (refreshed != null && refreshed.isNotEmpty) {
            for (final streamUri in buildStreamUris()) {
              final reqTimeout = remaining();
              if (reqTimeout == Duration.zero) break;
              try {
                final res = await http
                    .get(streamUri, headers: {'Accept': 'application/json', 'Authorization': 'Bearer $refreshed'})
                    .timeout(reqTimeout);
                final extracted = _extractStreamUrlFromResponse(res);
                if (extracted != null) return extracted;
              } catch (e) {
                AppLogger.debug('StreamResolver', 'Handled exception: $e');
              }
            }
          }
          shouldTryGuestFallback = true;
        }
      }

      if (shouldTryGuestFallback) {
        final sid = await _getOrCreateGuestSessionId();
        final st = await _mintGuestStreamToken(base, trackId, sid);
        if (st != null && st.isNotEmpty) {
          for (final streamUri in buildStreamUris(st: st, sid: sid)) {
            try {
              final res = await http
                  .get(streamUri, headers: {'Accept': 'application/json', 'X-Session-ID': sid})
                  .timeout(const Duration(seconds: 4));
              final extracted = _extractStreamUrlFromResponse(res);
              if (extracted != null) return extracted;
            } catch (e) {
              AppLogger.debug('StreamResolver', 'Handled exception: $e');
            }
          }
        }
      }

      final searchUris = [
        Uri.parse('$base/api/music/search?query=${Uri.encodeComponent(cleanTitle)}'),
        Uri.parse('$base/api/music/search?q=${Uri.encodeComponent(cleanTitle)}'),
        Uri.parse('$base/music/search?query=${Uri.encodeComponent(cleanTitle)}'),
      ];

      for (final searchUri in searchUris) {
        try {
          final sRes = await http.get(searchUri, headers: {'Accept': 'application/json'}).timeout(const Duration(seconds: 4));
          if (sRes.statusCode == 200) {
            final data = jsonDecode(sRes.body);
            final List items = (data is Map && data['results'] is List)
                ? (data['results'] as List)
                : (data is List ? data : []);
            if (items.isNotEmpty) {
              final normTarget = StreamMatchUtils.normalizeForComparison(cleanTitle);
              Map? verified;
              for (final item in items) {
                if (item is! Map) continue;
                final itemId = (item['id'] ?? item['track_id'] ?? '').toString();
                if (itemId.isNotEmpty && itemId == trackId) {
                  verified = item;
                  break;
                }
                final itemTitle = StreamMatchUtils.normalizeForComparison(
                  (item['title'] ?? item['name'] ?? '').toString(),
                );
                if (normTarget.isNotEmpty &&
                    itemTitle.isNotEmpty &&
                    (itemTitle == normTarget ||
                        itemTitle.contains(normTarget) ||
                        normTarget.contains(itemTitle))) {
                  verified ??= item;
                }
              }
              if (verified != null) {
                final u = verified['stream_url'] ?? verified['audio_url'] ?? verified['url'];
                if (u != null && u.toString().isNotEmpty) {
                  return u.toString();
                }
              }
            }
          }
        } catch (e) {
          AppLogger.debug('StreamResolver', 'Handled exception: $e');
        }
      }
    } catch (e) {
      AppLogger.debug('StreamResolver', 'Handled exception: $e');
    }
    return null;
  }
}
