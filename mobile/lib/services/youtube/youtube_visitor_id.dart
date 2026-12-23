import 'dart:convert';

import 'package:http/http.dart' as http;

/// Caches the anonymous YouTube visitor ID sent by non-web InnerTube clients.
class YouTubeVisitorId {
  YouTubeVisitorId._();

  static String _cached = '';
  static Future<String>? _inFlight;

  static void clear() => _cached = '';

  static Future<String> get() {
    if (_cached.isNotEmpty) return Future.value(_cached);
    return _inFlight ??= _fetch().whenComplete(() => _inFlight = null);
  }

  static Future<String> _fetch() async {
    try {
      final res = await http
          .post(
            Uri.parse('https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'context': {
                'client': {'clientName': 'ANDROID_VR', 'clientVersion': '1.65.10'},
              },
            }),
          )
          .timeout(const Duration(seconds: 3));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        _cached = (data['responseContext'] as Map?)?['visitorData']?.toString() ?? '';
      }
    } catch (_) {
      // Resolution continues without a visitor ID.
    }
    return _cached;
  }
}
