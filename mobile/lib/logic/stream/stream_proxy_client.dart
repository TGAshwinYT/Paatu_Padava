import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../core/app_config.dart';
import '../../domain/models/song.dart';
import '../../services/platform/app_logger.dart';
import '../../services/auth/auth_manager.dart';
import '../../services/auth/secure_storage_service.dart';
import 'stream_match_utils.dart';

/// Backend stream proxy and guest stream-token client for [DefaultStreamResolver].
class StreamProxyClient {
  static const String _guestSidKey = 'guest_session_id';
  static const String _guestTokenKey = 'guest_session_token';
  static const String _guestExpKey = 'guest_session_exp';
  static Future<({String sid, String token})?>? _inFlightGuestSession;

  static Future<({String sid, String token})?> _getOrCreateGuestSession(String base) {
    final existing = _inFlightGuestSession;
    if (existing != null) return existing;
    final future = _getOrCreateGuestSessionImpl(base).whenComplete(() {
      _inFlightGuestSession = null;
    });
    _inFlightGuestSession = future;
    return future;
  }

  static Future<({String sid, String token})?> _getOrCreateGuestSessionImpl(String base) async {
    try {
      final existingSid = await SecureStorageService.read(_guestSidKey);
      final existingTok = await SecureStorageService.read(_guestTokenKey);
      final expRaw = await SecureStorageService.read(_guestExpKey);
      final expMs = int.tryParse(expRaw ?? '') ?? 0;
      if (existingSid != null &&
          existingSid.isNotEmpty &&
          existingTok != null &&
          existingTok.isNotEmpty &&
          DateTime.now().millisecondsSinceEpoch < expMs - 60000) {
        return (sid: existingSid, token: existingTok);
      }

      final res = await http
          .post(Uri.parse('$base/api/auth/guest-session'), headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        if (data is Map && data['session_id'] != null && data['guest_token'] != null) {
          final sid = data['session_id'].toString();
          final tok = data['guest_token'].toString();
          final expiresIn = int.tryParse(data['expires_in']?.toString() ?? '') ?? 86400;
          final expAt = DateTime.now().millisecondsSinceEpoch + (expiresIn * 1000);
          await SecureStorageService.write(_guestSidKey, sid);
          await SecureStorageService.write(_guestTokenKey, tok);
          await SecureStorageService.write(_guestExpKey, expAt.toString());
          return (sid: sid, token: tok);
        }
      }
    } catch (e) {
      AppLogger.debug('StreamResolver', 'Guest session acquisition notice: $e');
    }
    return null;
  }

  static Future<String?> _mintGuestStreamToken(
    String base,
    String trackId,
    String sid,
    String guestToken,
  ) async {
    try {
      final tokenUri = Uri.parse('$base/api/music/stream-token');
      final res = await http
          .post(
            tokenUri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'X-Session-ID': sid,
              'X-Guest-Token': guestToken,
            },
            body: jsonEncode({'song_id': trackId, 'purpose': 'stream'}),
          )
          .timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        if (data is Map && data['token'] != null) {
          return data['token'].toString();
        }
      } else if (res.statusCode == 401) {
        await SecureStorageService.delete(_guestTokenKey);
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
      final proxyUrl = data['proxy_url']?.toString();
      if (proxyUrl != null && proxyUrl.isNotEmpty) {
        if (proxyUrl.startsWith('/')) {
          final base = AppConfig.backendUrl.replaceAll(RegExp(r'/+$'), '');
          if (base.isNotEmpty) return '$base$proxyUrl';
        } else {
          return proxyUrl;
        }
      }
      final u = data['url'] ?? data['audio_url'] ?? data['stream_url'];
      if (u != null && u.toString().isNotEmpty) {
        final raw = u.toString();
        if (raw.contains('googlevideo.com')) {
          AppLogger.log('StreamResolver', 'Rejected raw backend googlevideo.com URL to prevent IP-mismatch 403');
          return null;
        }
        return raw;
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
            if (res.statusCode == 429) {
              AppLogger.log('StreamResolver', 'Rate limited (429) on stream endpoint; skipping fallbacks');
              return null;
            }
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
                if (res.statusCode == 429) {
                  AppLogger.log('StreamResolver', 'Rate limited (429) on refreshed stream endpoint; skipping fallbacks');
                  return null;
                }
              } catch (e) {
                AppLogger.debug('StreamResolver', 'Handled exception: $e');
              }
            }
          }
          shouldTryGuestFallback = true;
        }
      }

      if (shouldTryGuestFallback) {
        final guestSession = await _getOrCreateGuestSession(base);
        if (guestSession != null) {
          final st = await _mintGuestStreamToken(base, trackId, guestSession.sid, guestSession.token);
          if (st != null && st.isNotEmpty) {
            for (final streamUri in buildStreamUris(st: st, sid: guestSession.sid)) {
              try {
                final res = await http
                    .get(streamUri, headers: {'Accept': 'application/json', 'X-Session-ID': guestSession.sid})
                    .timeout(const Duration(seconds: 4));
                final extracted = _extractStreamUrlFromResponse(res);
                if (extracted != null) return extracted;
                if (res.statusCode == 429) {
                  AppLogger.log('StreamResolver', 'Rate limited (429) on guest stream endpoint; skipping fallbacks');
                  return null;
                }
              } catch (e) {
                AppLogger.debug('StreamResolver', 'Handled exception: $e');
              }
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
          if (sRes.statusCode == 429) {
            AppLogger.log('StreamResolver', 'Rate limited (429) on backend search fallback; stopping retries');
            break;
          }
          if (sRes.statusCode == 200) {
            final data = jsonDecode(sRes.body);
            final List items = (data is Map && data['results'] is List)
                ? (data['results'] as List)
                : (data is List ? data : []);
            if (items.isNotEmpty) {
              final targetSong = Song(
                id: trackId,
                title: cleanTitle,
                artist: '',
                album: '',
                duration: 0,
                coverUrl: '',
              );
              Map? verified;
              for (final item in items) {
                if (item is! Map) continue;
                final itemId = (item['id'] ?? item['track_id'] ?? '').toString();
                if (itemId.isNotEmpty && itemId == trackId) {
                  verified = item;
                  break;
                }
                final candSong = Song(
                  id: itemId,
                  title: (item['title'] ?? item['name'] ?? '').toString(),
                  artist: (item['artist'] ?? '').toString(),
                  album: '',
                  duration: (item['duration'] as num?)?.toInt() ?? 0,
                  coverUrl: '',
                );
                if (StreamMatchUtils.verifyMatch(candSong, targetSong)) {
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
