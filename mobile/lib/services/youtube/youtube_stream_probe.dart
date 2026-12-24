part of '../youtube_client.dart';

final Map<String, List<String>> _verifiedCandidateUrls = {};
final Map<String, Set<String>> _failedCandidateUrls = {};

bool _isRemovedOrPrivateReasonImpl(String reason) {
  final lower = reason.toLowerCase();
  return lower.contains('removed') ||
      lower.contains('private') ||
      lower.contains('terminated') ||
      lower.contains('copyright') ||
      lower.contains('deleted') ||
      lower.contains('account associated with this video');
}

void _recordFailedCandidateUrlImpl(String cleanId, String url) {
  if (cleanId.isEmpty || url.isEmpty) return;
  if (_failedCandidateUrls.length >= 100 && !_failedCandidateUrls.containsKey(cleanId)) {
    _failedCandidateUrls.remove(_failedCandidateUrls.keys.first);
  }
  _failedCandidateUrls.putIfAbsent(cleanId, () => <String>{}).add(url);
}

void _clearCandidateUrlCachesImpl() {
  _verifiedCandidateUrls.clear();
  _failedCandidateUrls.clear();
}

String? _nextVerifiedCandidateUrlImpl(String cleanId) {
  final list = _verifiedCandidateUrls[cleanId];
  if (list == null || list.isEmpty) return null;
  final failed = _failedCandidateUrls[cleanId] ?? const <String>{};
  for (final url in list) {
    if (!failed.contains(url) && !YouTubeClient.isLinkExpired(url)) {
      return url;
    }
  }
  _verifiedCandidateUrls.remove(cleanId);
  return null;
}

Future<bool> _probeStreamUrlImpl(
  String url, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  if (url.isEmpty || YouTubeClient.isLinkExpired(url)) return false;
  try {
    final uri = Uri.parse(url);
    final host = uri.host.toLowerCase();
    final isGoogleVideo = host.contains('googlevideo.com');
    final isHls = url.contains('.m3u8') || url.contains('hls_variant');
    final clen = int.tryParse(uri.queryParameters['clen'] ?? '') ?? 0;
    final useChunkProbe =
        isGoogleVideo && !isHls && (clen > 0 || YouTubeChunkProxy.usesHeaderRange(url));
    const int probeBytes = 65536;
    final Uri probeUri = useChunkProbe
        ? YouTubeChunkProxy.buildChunkUri(url, 0, probeBytes - 1)
        : uri;
    final Map<String, String> headers;
    if (useChunkProbe) {
      headers = YouTubeChunkProxy.buildChunkHeaders(url, 0, probeBytes - 1);
    } else if (isGoogleVideo) {
      final ua = YouTubeClient.userAgentForUrl(url);
      headers = isHls
          ? {'User-Agent': ua, 'Accept': '*/*'}
          : {'Range': 'bytes=0-1024', 'User-Agent': ua, 'Accept': '*/*'};
    } else {
      headers = {'Range': 'bytes=0-1024', 'Accept': '*/*'};
    }
    final client = http.Client();
    try {
      final req = http.Request('GET', probeUri)..headers.addAll(headers);
      final streamed = await client.send(req).timeout(timeout);
      var isValid = streamed.statusCode == 200 || streamed.statusCode == 206;
      // Some URLs serve only the first bytes, then 403. Test a later byte too.
      if (isValid && useChunkProbe && clen > probeBytes) {
        final later = http.Request(
            'GET', YouTubeChunkProxy.buildChunkUri(url, probeBytes, probeBytes + 1))
          ..headers.addAll(
              YouTubeChunkProxy.buildChunkHeaders(url, probeBytes, probeBytes + 1));
        final res = await client.send(later).timeout(timeout);
        isValid = res.statusCode == 200 || res.statusCode == 206;
        if (!isValid) {
          AppLogger.log('YouTubeClient', 'Stream probe rejected at byte $probeBytes: HTTP ${res.statusCode}');
        }
      }
      if (isValid && useChunkProbe) {
        final collected = <int>[];
        await for (final chunk in streamed.stream.timeout(timeout)) {
          if (collected.length < probeBytes) {
            final remaining = probeBytes - collected.length;
            collected.addAll(chunk.length <= remaining ? chunk : chunk.sublist(0, remaining));
          }
          if (collected.length >= probeBytes) break;
        }
        if (collected.isNotEmpty) {
          YouTubeChunkProxy.cacheProbePrefix(url, Uint8List.fromList(collected));
        }
      } else if (!isValid) {
        AppLogger.log('YouTubeClient', 'Stream probe rejected URL: HTTP ${streamed.statusCode} for $url');
      }
      return isValid;
    } finally {
      client.close();
    }
  } catch (e) {
    AppLogger.log('YouTubeClient', 'Stream probe network/timeout error: $e');
    return false;
  }
}
