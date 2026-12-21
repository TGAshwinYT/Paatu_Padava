part of 'youtube_chunk_proxy.dart';

class _ProxiedStreamEntry {
  String remoteUrl;
  int contentLength;
  final String contentType;
  final Future<String?> Function()? onRefreshUrl;
  final String itag;
  final Uint8List? initialPrefix;
  bool refreshUsed = false;
  bool loggedStart = false;

  _ProxiedStreamEntry({
    required this.remoteUrl,
    required this.contentLength,
    required this.contentType,
    required this.itag,
    this.initialPrefix,
    this.onRefreshUrl,
  });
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
  final start = startStr.isEmpty ? 0 : (int.tryParse(startStr) ?? 0);
  final end = endStr.isEmpty
      ? totalLength - 1
      : (int.tryParse(endStr) ?? (totalLength - 1)).clamp(start, totalLength - 1);
  return (start.clamp(0, totalLength - 1), end, true);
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

Future<void> _drainQuietlyImpl(Future<http.StreamedResponse>? pending) async {
  if (pending == null) return;
  try {
    final resp = await pending;
    await resp.stream.drain<void>();
  } catch (_) {}
}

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
    } catch (_) {}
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

