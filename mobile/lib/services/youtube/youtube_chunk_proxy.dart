import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../platform/app_logger.dart';
import 'youtube_header_utils.dart';

class _ProxiedStreamEntry {
  final String remoteUrl;
  final int contentLength;
  final String contentType;

  _ProxiedStreamEntry({
    required this.remoteUrl,
    required this.contentLength,
    required this.contentType,
  });
}

/// Loopback HTTP proxy that translates player open-ended Range requests into
/// bounded 512 KB `&range=start-end` requests for YouTube `googlevideo.com` URLs
/// (bypassing HTTP 403 on full-stream/open-ended `c=IOS` requests).
class YouTubeChunkProxy {
  YouTubeChunkProxy._();
  static final YouTubeChunkProxy instance = YouTubeChunkProxy._();

  static const int chunkSizeBytes = 512 * 1024;
  static const int _maxEntries = 32;

  HttpServer? _server;
  Future<HttpServer>? _starting;
  final LinkedHashMap<String, _ProxiedStreamEntry> _entries = LinkedHashMap();
  int _nextId = 1;
  final http.Client _httpClient = http.Client();

  Future<HttpServer> _ensureStarted() async {
    final existing = _server;
    if (existing != null) return existing;
    final pending = _starting;
    if (pending != null) return pending;

    final completer = Completer<HttpServer>();
    _starting = completer.future;
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen(_handleRequest, onError: (Object e) {
        AppLogger.debug('YouTubeChunkProxy', 'Server error: $e');
      });
      _server = server;
      completer.complete(server);
      return server;
    } catch (e, st) {
      completer.completeError(e, st);
      rethrow;
    } finally {
      _starting = null;
    }
  }

  /// Registers [remoteUrl] and returns a loopback URL safe for ExoPlayer / AVPlayer / mpv.
  Future<String> registerStream(String remoteUrl) async {
    final uri = Uri.tryParse(remoteUrl);
    final clen = int.tryParse(uri?.queryParameters['clen'] ?? '') ?? 0;
    final mimeRaw = uri?.queryParameters['mime'] ?? '';
    final contentType = mimeRaw.isNotEmpty
        ? Uri.decodeComponent(mimeRaw)
        : (remoteUrl.contains('itag=251') ||
                remoteUrl.contains('itag=250') ||
                remoteUrl.contains('itag=249')
            ? 'audio/webm'
            : 'audio/mp4');

    final server = await _ensureStarted();
    final key = '${_nextId++}';
    _entries[key] = _ProxiedStreamEntry(
      remoteUrl: remoteUrl,
      contentLength: clen,
      contentType: contentType,
    );
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    return 'http://127.0.0.1:${server.port}/s/$key';
  }

  /// Builds a chunked YouTube CDN URL covering inclusive byte bounds [start]..[end].
  static Uri buildChunkUri(String remoteUrl, int start, int end) {
    final uri = Uri.parse(remoteUrl);
    final qp = Map<String, String>.from(uri.queryParameters);
    qp['range'] = '$start-$end';
    return uri.replace(queryParameters: qp);
  }

  /// Parses an HTTP `Range: bytes=start-end` header against [totalLength].
  static (int start, int end, bool isPartial) parseRangeHeader(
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

  Future<void> _handleRequest(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    if (segments.length != 2 || segments[0] != 's') {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final entry = _entries[segments[1]];
    if (entry == null || entry.contentLength <= 0) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final total = entry.contentLength;
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    final (start, end, isPartial) = parseRangeHeader(rangeHeader, total);
    final responseLength = (end - start) + 1;

    if (request.method == 'HEAD') {
      request.response.statusCode =
          isPartial ? HttpStatus.partialContent : HttpStatus.ok;
      request.response.headers.set(HttpHeaders.contentTypeHeader, entry.contentType);
      request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      request.response.headers.set(HttpHeaders.contentLengthHeader, responseLength);
      if (isPartial) {
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$total',
        );
      }
      await request.response.close();
      return;
    }

    final headers = YouTubeHeaderUtils.headersForUrl(entry.remoteUrl);
    int offset = start;
    bool headersSent = false;
    try {
      while (offset <= end) {
        final chunkEnd = (offset + chunkSizeBytes - 1) <= end
            ? (offset + chunkSizeBytes - 1)
            : end;
        final chunkUri = buildChunkUri(entry.remoteUrl, offset, chunkEnd);
        final req = http.Request('GET', chunkUri)..headers.addAll(headers);
        final streamed = await _httpClient.send(req).timeout(
              const Duration(seconds: 10),
            );
        if (streamed.statusCode != 200 && streamed.statusCode != 206) {
          AppLogger.log(
            'YouTubeChunkProxy',
            'Chunk HTTP ${streamed.statusCode} for range $offset-$chunkEnd',
          );
          try {
            await streamed.stream.drain<void>();
          } catch (_) {}
          if (!headersSent) {
            final status = (streamed.statusCode == HttpStatus.forbidden ||
                    streamed.statusCode == HttpStatus.notFound ||
                    streamed.statusCode == HttpStatus.gone)
                ? streamed.statusCode
                : HttpStatus.badGateway;
            request.response.statusCode = status;
            request.response.headers.set(HttpHeaders.contentLengthHeader, 0);
          }
          break;
        }
        if (!headersSent) {
          request.response.statusCode =
              isPartial ? HttpStatus.partialContent : HttpStatus.ok;
          request.response.headers
              .set(HttpHeaders.contentTypeHeader, entry.contentType);
          request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          request.response.headers
              .set(HttpHeaders.contentLengthHeader, responseLength);
          if (isPartial) {
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/$total',
            );
          }
          headersSent = true;
        }
        await for (final bytes in streamed.stream) {
          request.response.add(bytes);
        }
        await request.response.flush();
        offset = chunkEnd + 1;
      }
    } catch (e) {
      AppLogger.debug('YouTubeChunkProxy', 'Stream ended/aborted at $offset: $e');
      if (!headersSent) {
        try {
          request.response.statusCode = HttpStatus.badGateway;
          request.response.headers.set(HttpHeaders.contentLengthHeader, 0);
        } catch (_) {}
      }
    } finally {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  /// Stops the loopback server and clears cached stream entries.
  Future<void> dispose() async {
    _entries.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }
}
