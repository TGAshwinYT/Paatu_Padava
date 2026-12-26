part of 'youtube_chunk_proxy.dart';

class _ProxiedStreamEntry {
  String remoteUrl;
  int contentLength;
  String contentType;
  final Future<String?> Function()? onRefreshUrl;
  String itag;
  final Uint8List? initialPrefix;
  bool refreshUsed = false;
  bool loggedStart = false;
  bool failedForbidden = false;

  _ProxiedStreamEntry({
    required this.remoteUrl,
    required this.contentLength,
    required this.contentType,
    required this.itag,
    this.initialPrefix,
    this.onRefreshUrl,
  });

  factory _ProxiedStreamEntry.fromUrl(
    String remoteUrl, {
    Uint8List? initialPrefix,
    Future<String?> Function()? onRefreshUrl,
  }) {
    final entry = _ProxiedStreamEntry(
      remoteUrl: remoteUrl,
      contentLength: 0,
      contentType: 'audio/mp4',
      itag: '',
      initialPrefix: initialPrefix,
      onRefreshUrl: onRefreshUrl,
    );
    entry.applyUrl(remoteUrl);
    return entry;
  }

  void applyUrl(String url) {
    remoteUrl = url;
    final uri = Uri.tryParse(url);
    contentLength = int.tryParse(uri?.queryParameters['clen'] ?? '') ?? 0;
    itag = uri?.queryParameters['itag'] ?? '';
    final mimeRaw = uri?.queryParameters['mime'] ?? '';
    contentType = mimeRaw.isNotEmpty
        ? Uri.decodeComponent(mimeRaw)
        : (url.contains('itag=251') ||
                url.contains('itag=250') ||
                url.contains('itag=249')
            ? 'audio/webm'
            : 'audio/mp4');
  }
}

int? _parseContentRangeTotalImpl(String? contentRange) {
  if (contentRange == null || contentRange.isEmpty) return null;
  final slashIdx = contentRange.lastIndexOf('/');
  if (slashIdx < 0 || slashIdx == contentRange.length - 1) return null;
  final totalStr = contentRange.substring(slashIdx + 1).trim();
  if (totalStr == '*') return null;
  return int.tryParse(totalStr);
}

bool _isValidRefreshImpl(_ProxiedStreamEntry entry, String candidateUrl) {
  final uri = Uri.tryParse(candidateUrl);
  if (uri == null || candidateUrl.isEmpty) return false;
  final newItag = uri.queryParameters['itag'] ?? '';
  final newClen = int.tryParse(uri.queryParameters['clen'] ?? '') ?? 0;
  if (entry.itag.isNotEmpty && newItag.isNotEmpty && newItag != entry.itag) {
    return false;
  }
  if (entry.contentLength > 0 && newClen > 0 && newClen != entry.contentLength) {
    return false;
  }
  return true;
}

(int start, int end, bool isPartial) _parseRangeHeaderImpl(
  String? header,
  int totalLength,
) {
  if (header == null || header.isEmpty || totalLength <= 0) {
    return (0, totalLength > 0 ? totalLength - 1 : 0, false);
  }
  final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
  if (match == null) {
    return (0, totalLength - 1, false);
  }
  final startStr = match.group(1) ?? '';
  final endStr = match.group(2) ?? '';
  final safeMax = totalLength - 1;
  if (startStr.isEmpty && endStr.isEmpty) {
    return (0, safeMax, false);
  }
  if (startStr.isEmpty) {
    final suffix = int.tryParse(endStr) ?? 0;
    if (suffix <= 0) return (0, safeMax, false);
    final start = (totalLength - suffix).clamp(0, safeMax);
    return (start, safeMax, true);
  }
  final rawStart = int.tryParse(startStr) ?? 0;
  final start = rawStart.clamp(0, safeMax);
  final end = endStr.isEmpty
      ? safeMax
      : (int.tryParse(endStr) ?? safeMax).clamp(start, safeMax);
  return (start, end, true);
}

void _writeProxyResponseHeadersImpl(
  HttpResponse response,
  _ProxiedStreamEntry entry,
  int start,
  int end,
  int total,
  int responseLength,
  bool isPartial,
) {
  response.statusCode = isPartial ? HttpStatus.partialContent : HttpStatus.ok;
  response.headers.set(HttpHeaders.contentTypeHeader, entry.contentType);
  response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
  response.headers.set(HttpHeaders.contentLengthHeader, responseLength);
  if (isPartial) {
    response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $start-$end/$total',
    );
  }
}

int _chunkEndForImpl(int offset, int start, int end) {
  final size = offset == start
      ? YouTubeChunkProxy.chunkSizeBytes
      : YouTubeChunkProxy.largeChunkSizeBytes;
  final candidate = offset + size - 1;
  return candidate <= end ? candidate : end;
}

typedef _PrefetchResult = ({
  http.StreamedResponse? response,
  Object? error,
  StackTrace? stackTrace,
});

bool _isChunkableHttpUrlImpl(String? url) {
  if (url == null || url.isEmpty || url.contains('.m3u8')) return false;
  final uri = Uri.tryParse(url);
  return uri != null && uri.scheme.startsWith('http');
}

Future<void> _drainQuietlyImpl(Future<_PrefetchResult>? pending) async {
  if (pending == null) return;
  try {
    final res = await pending;
    if (res.response != null) {
      await res.response!.stream.drain<void>().timeout(const Duration(seconds: 3));
    }
  } catch (e) {
    AppLogger.debug('YouTubeChunkProxy', 'Prefetch drain notice: $e');
  }
}

Future<http.StreamedResponse> _sendChunkRequestImpl(
  http.Client client,
  _ProxiedStreamEntry entry,
  int offset,
  int chunkEnd,
) =>
    client
        .send(http.Request('GET', YouTubeChunkProxy.buildChunkUri(entry.remoteUrl, offset, chunkEnd))
          ..headers.addAll(YouTubeChunkProxy.buildChunkHeaders(entry.remoteUrl, offset, chunkEnd)))
        .timeout(YouTubeChunkProxy._headerTimeout);

Future<_PrefetchResult> _prefetchChunkImpl(
  http.Client client,
  _ProxiedStreamEntry entry,
  int offset,
  int chunkEnd,
) =>
    _sendChunkRequestImpl(client, entry, offset, chunkEnd).then<_PrefetchResult>(
      (resp) => (response: resp, error: null, stackTrace: null),
      onError: (Object e, StackTrace st) =>
          (response: null, error: e, stackTrace: st),
    );

Future<int> _resolveMissingContentLengthImpl(
  http.Client client,
  _ProxiedStreamEntry entry,
) async {
  try {
    final chunkUri = YouTubeChunkProxy.buildChunkUri(entry.remoteUrl, 0, 1);
    final req = http.Request('GET', chunkUri)
      ..headers.addAll(YouTubeChunkProxy.buildChunkHeaders(entry.remoteUrl, 0, 1));
    final streamed = await client.send(req).timeout(YouTubeChunkProxy._headerTimeout);
    try {
      await streamed.stream.drain<void>().timeout(YouTubeChunkProxy._bodyIdleTimeout);
    } catch (e) {
      AppLogger.debug('YouTubeChunkProxy', 'Probe drain notice: $e');
    }
    final total = _parseContentRangeTotalImpl(streamed.headers['content-range']);
    if (total != null && total > 0) {
      entry.contentLength = total;
      return total;
    }
    final cl = int.tryParse(streamed.headers['content-length'] ?? '') ?? 0;
    if (streamed.statusCode == HttpStatus.ok && cl > 2) {
      entry.contentLength = cl;
      return cl;
    }
  } catch (e) {
    AppLogger.debug('YouTubeChunkProxy', 'Missing clen probe failed: $e');
  }
  return 0;
}

