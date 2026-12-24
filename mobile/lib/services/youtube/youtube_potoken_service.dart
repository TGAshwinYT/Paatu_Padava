import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../platform/app_logger.dart';

class PoTokenPair {
  final String poToken;
  final String visitorData;
  final DateTime fetchedAt;

  const PoTokenPair({
    required this.poToken,
    required this.visitorData,
    required this.fetchedAt,
  });

  bool isExpired({Duration ttl = const Duration(minutes: 30)}) =>
      DateTime.now().difference(fetchedAt) >= ttl;
}

/// Generates and caches YouTube BotGuard PO tokens (`pot` + `visitorData`) on
/// Android using a headless native WebView (`com.tamilgaming.paatupadava/potoken`).
class YouTubePoTokenService {
  YouTubePoTokenService._();

  static const MethodChannel _channel = MethodChannel('com.tamilgaming.paatupadava/potoken');
  static const Duration _mintTimeout = Duration(seconds: 12);

  static PoTokenPair? _cached;
  static Future<PoTokenPair?>? _inFlight;
  static Future<PoTokenPair?> Function(String videoId)? _testOverrideMint;
  static bool _channelUnavailable = false;
  static String? _cachedVisitorData;

  /// Returns a cached non-expired token pair synchronously if available.
  static PoTokenPair? get cachedPair {
    final c = _cached;
    if (c == null || c.isExpired()) return null;
    return c;
  }

  /// Clears cached token state (used on invalidation or in unit tests).
  static void clearCache() {
    _cached = null;
  }

  @visibleForTesting
  static void setTestMintOverride(Future<PoTokenPair?> Function(String videoId)? fn) {
    _testOverrideMint = fn;
    _cached = null;
    _inFlight = null;
    _channelUnavailable = false;
    _cachedVisitorData = null;
  }

  /// Returns a valid [PoTokenPair], deduplicating concurrent mint requests.
  static Future<PoTokenPair?> getOrMint({String videoId = 'dQw4w9WgXcQ'}) async {
    final existing = cachedPair;
    if (existing != null) return existing;

    final pending = _inFlight;
    if (pending != null) return pending;

    final future = _mint(videoId);
    _inFlight = future;
    try {
      final result = await future;
      if (result != null && result.poToken.isNotEmpty) {
        _cached = result;
      }
      return result;
    } finally {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    }
  }

  static Future<PoTokenPair?> _mint(String videoId) async {
    final override = _testOverrideMint;
    if (override != null) {
      try {
        return await override(videoId);
      } catch (_) {
        return null;
      }
    }
    if (_channelUnavailable) {
      return await _fetchVisitorDataOnly(videoId);
    }
    try {
      final raw = await _channel
          .invokeMapMethod<String, dynamic>('generatePoToken', {'videoId': videoId})
          .timeout(_mintTimeout, onTimeout: () => null);
      if (raw == null) return null;
      final poToken = raw['poToken']?.toString().trim() ?? '';
      final visitorData = raw['visitorData']?.toString().trim() ?? '';
      if (poToken.isEmpty) return null;
      AppLogger.log('YouTubePoTokenService', 'Minted on-device PO token (${poToken.length} chars)');
      return PoTokenPair(
        poToken: poToken,
        visitorData: visitorData,
        fetchedAt: DateTime.now(),
      );
    } on MissingPluginException {
      _channelUnavailable = true;
      return await _fetchVisitorDataOnly(videoId);
    } catch (e) {
      AppLogger.debug('YouTubePoTokenService', 'PO token mint notice: $e');
      return null;
    }
  }

  /// Desktop fallback (Windows/Linux without native WebView channel): extracts
  /// `VISITOR_DATA` from YouTube embed HTML so InnerTube requests stay valid.
  static Future<PoTokenPair?> _fetchVisitorDataOnly(String videoId) async {
    final existing = _cachedVisitorData;
    if (existing != null && existing.isNotEmpty) {
      return PoTokenPair(poToken: '', visitorData: existing, fetchedAt: DateTime.now());
    }
    try {
      final res = await http
          .get(Uri.parse('https://www.youtube.com/embed/$videoId'))
          .timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) {
        final match = RegExp(r'"VISITOR_DATA"\s*:\s*"([^"]+)"').firstMatch(res.body);
        final vd = match?.group(1) ?? '';
        if (vd.isNotEmpty) {
          _cachedVisitorData = vd;
          return PoTokenPair(poToken: '', visitorData: vd, fetchedAt: DateTime.now());
        }
      }
    } catch (e) {
      AppLogger.debug('YouTubePoTokenService', 'Visitor data fallback notice: $e');
    }
    return null;
  }

  /// Appends `&pot=<poToken>` to `googlevideo.com` URLs when missing.
  static String appendPotIfNeeded(String url, String? poToken) {
    if (url.isEmpty || poToken == null || poToken.isEmpty) return url;
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    if (!uri.host.toLowerCase().contains('googlevideo.com')) return url;
    if (uri.queryParameters.containsKey('pot')) return url;
    final qp = Map<String, String>.from(uri.queryParameters);
    qp['pot'] = poToken;
    return uri.replace(queryParameters: qp).toString();
  }
}
