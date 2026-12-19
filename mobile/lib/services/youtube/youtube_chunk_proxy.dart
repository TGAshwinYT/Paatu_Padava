import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../platform/app_logger.dart';
import 'youtube_header_utils.dart';

part 'youtube_chunk_proxy_helpers.dart';

/// Loopback HTTP proxy that translates player open-ended Range requests into
/// bounded 512 KB chunked requests for YouTube `googlevideo.com` URLs
/// (using `?range=start-end` for iOS/VR/Web/TV clients and `Range:` headers for `c=ANDROID`).
class YouTubeChunkProxy {
  YouTubeChunkProxy._();
  static final YouTubeChunkProxy instance = YouTubeChunkProxy._();

  static const int chunkSizeBytes = 512 * 1024;
  static const int _maxEntries = 32;
  static const Duration _headerTimeout = Duration(seconds: 10);
  static const Duration _bodyIdleTimeout = Duration(seconds: 15);
  static const Duration _retryDelay = Duration(milliseconds: 300);

  HttpServer? _server;
  Future<HttpServer>? _starting;
  final LinkedHashMap<String, _ProxiedStreamEntry> _entries = LinkedHashMap();
  int _nextId = 1;
  final http.Client _httpClient = http.Client();

  /// Wraps adaptive `googlevideo.com` URLs through the local chunk proxy.
  /// Returns [url] unchanged for non-googlevideo URLs, HLS manifests, or local files.
  static Future<String> wrapIfNeeded(
    String url, {
    Future<String?> Function()? onRefreshUrl,
  }) async {
    if (url.isEmpty) return url;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.scheme.startsWith('http')) return url;
    if (!uri.host.toLowerCase().contains('googlevideo.com')) return url;
    if (url.contains('.m3u8') || url.contains('hls_variant')) return url;
    try {
      return await instance.registerStream(url, onRefreshUrl: onRefreshUrl);
    } catch (e) {
      AppLogger.debug('YouTubeChunkProxy', 'wrapIfNeeded fallback to direct URI: $e');
      return url;
    }
  }

  /// Returns true if [url] belongs to the `c=ANDROID` client, which expects
  /// HTTP `Range: bytes=start-end` headers rather than `&range=start-end`.
  static bool usesHeaderRange(String url) {
    final c = Uri.tryParse(url)?.queryParameters['c']?.toUpperCase();
    return c == 'ANDROID';
  }

  /// Builds a chunked YouTube CDN URI covering inclusive byte bounds [start]..[end].
  /// For `c=ANDROID`, the URI is returned unchanged and the range is sent via header.
  static Uri buildChunkUri(String remoteUrl, int start, int end) {
    final uri = Uri.parse(remoteUrl);
    if (usesHeaderRange(remoteUrl)) return uri;
    final qp = Map<String, String>.from(uri.queryParameters);
    qp['range'] = '$start-$end';
    return uri.replace(queryParameters: qp);
  }

  /// Builds HTTP headers for a bounded chunk request [start]..[end].
  static Map<String, String> buildChunkHeaders(String remoteUrl, int start, int end) {
    final headers = YouTubeHeaderUtils.headersForUrl(remoteUrl);
    if (usesHeaderRange(remoteUrl)) {
      headers[HttpHeaders.rangeHeader] = 'bytes=$start-$end';
    }
    return headers;
  }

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
  Future<String> registerStream(
    String remoteUrl, {
    Future<String?> Function()? onRefreshUrl,
  }) async {
    final uri = Uri.tryParse(remoteUrl);
    final clen = int.tryParse(uri?.queryParameters['clen'] ?? '') ?? 0;
    final itag = uri?.queryParameters['itag'] ?? '';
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
      itag: itag,
      onRefreshUrl: onRefreshUrl,
    );
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    return 'http://127.0.0.1:${server.port}/s/$key';
  }

  /// Parses an HTTP `Range: bytes=start-end` header against [totalLength].
  static (int start, int end, bool isPartial) parseRangeHeader(
    String? header,
    int totalLength,
  ) =>
      _parseRangeHeaderImpl(header, totalLength);

  static int? _parseContentRangeTotal(String? contentRange) =>
      _parseContentRangeTotalImpl(contentRange);

  Future<int> _resolveMissingContentLength(_ProxiedStreamEntry entry) async {
    try {
      final chunkUri = buildChunkUri(entry.remoteUrl, 0, 1);
      final req = http.Request('GET', chunkUri)
        ..headers.addAll(buildChunkHeaders(entry.remoteUrl, 0, 1));
      final streamed = await _httpClient.send(req).timeout(_headerTimeout);
      try {
        await streamed.stream.drain<void>().timeout(_bodyIdleTimeout);
      } catch (_) {}
      final total = _parseContentRangeTotal(streamed.headers['content-range']);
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

  bool _isValidRefresh(_ProxiedStreamEntry entry, String candidateUrl) =>
      _isValidRefreshImpl(entry, candidateUrl);

  Future<void> _handleRequest(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    if (segments.length != 2 || segments[0] != 's') {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final entry = _entries[segments[1]];
    if (entry == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    if (entry.contentLength <= 0) {
      await _resolveMissingContentLength(entry);
    }
    if (entry.contentLength <= 0) {
      request.response.statusCode = HttpStatus.badGateway;
      request.response.headers.set(HttpHeaders.contentLengthHeader, 0);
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

    int offset = start;
    bool headersSent = false;
    bool clientDisconnected = false;
    try {
      while (offset <= end && !clientDisconnected) {
        final chunkEnd = (offset + chunkSizeBytes - 1) <= end
            ? (offset + chunkSizeBytes - 1)
            : end;

        bool chunkDone = false;
        bool retriedChunk = false;
        int lastStatus = HttpStatus.badGateway;

        while (!chunkDone && !clientDisconnected) {
          int chunkBytesWritten = 0;
          try {
            final chunkUri = buildChunkUri(entry.remoteUrl, offset, chunkEnd);
            final req = http.Request('GET', chunkUri)
              ..headers.addAll(buildChunkHeaders(entry.remoteUrl, offset, chunkEnd));
            final streamed = await _httpClient.send(req).timeout(_headerTimeout);
            lastStatus = streamed.statusCode;

            if (!entry.loggedStart) {
              entry.loggedStart = true;
              final cTag = Uri.tryParse(entry.remoteUrl)?.queryParameters['c'] ?? '-';
              AppLogger.log(
                'YouTubeChunkProxy',
                'Stream start c=$cTag itag=${entry.itag.isEmpty ? '-' : entry.itag} clen=${entry.contentLength} firstChunk=$lastStatus',
              );
            }

            if (lastStatus == HttpStatus.forbidden &&
                !entry.refreshUsed &&
                entry.onRefreshUrl != null) {
              try {
                await streamed.stream.drain<void>();
              } catch (_) {}
              entry.refreshUsed = true;
              final refreshed = await entry.onRefreshUrl!.call();
              if (refreshed != null && _isValidRefresh(entry, refreshed)) {
                entry.remoteUrl = refreshed;
                AppLogger.log('YouTubeChunkProxy', 'refresh used for itag=${entry.itag}');
                continue;
              }
              AppLogger.log(
                'YouTubeChunkProxy',
                'refresh rejected (itag/clen mismatch) for itag=${entry.itag}',
              );
              break;
            }

            if (lastStatus != HttpStatus.ok && lastStatus != HttpStatus.partialContent) {
              AppLogger.log(
                'YouTubeChunkProxy',
                'Chunk HTTP $lastStatus for range $offset-$chunkEnd',
              );
              try {
                await streamed.stream.drain<void>();
              } catch (_) {}
              if (!retriedChunk) {
                retriedChunk = true;
                AppLogger.log('YouTubeChunkProxy', 'retry used for range $offset-$chunkEnd');
                await Future<void>.delayed(_retryDelay);
                continue;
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

            await for (final bytes in streamed.stream.timeout(_bodyIdleTimeout)) {
              try {
                request.response.add(bytes);
                chunkBytesWritten += bytes.length;
              } catch (_) {
                clientDisconnected = true;
                break;
              }
            }
            if (!clientDisconnected) {
              try {
                await request.response.flush();
              } catch (_) {
                clientDisconnected = true;
              }
            }
            chunkDone = true;
          } catch (e) {
            if (clientDisconnected) break;
            if (chunkBytesWritten == 0 && !retriedChunk) {
              retriedChunk = true;
              AppLogger.log(
                'YouTubeChunkProxy',
                'retry used after error on range $offset-$chunkEnd: $e',
              );
              await Future<void>.delayed(_retryDelay);
              continue;
            }
            rethrow;
          }
        }

        if (!chunkDone) {
          if (!headersSent && !clientDisconnected) {
            final status = (lastStatus == HttpStatus.forbidden ||
                    lastStatus == HttpStatus.notFound ||
                    lastStatus == HttpStatus.gone)
                ? lastStatus
                : HttpStatus.badGateway;
            request.response.statusCode = status;
            request.response.headers.set(HttpHeaders.contentLengthHeader, 0);
          }
          break;
        }
        offset = chunkEnd + 1;
      }
    } catch (e) {
      AppLogger.debug('YouTubeChunkProxy', 'Stream ended/aborted at $offset: $e');
      if (!headersSent && !clientDisconnected) {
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
