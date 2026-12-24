import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../network/dynamic_scraper_config_service.dart';
import '../platform/app_logger.dart';
import 'youtube_header_utils.dart';

part 'youtube_chunk_proxy_helpers.dart';

/// Loopback HTTP proxy that translates player open-ended Range requests into
/// bounded chunked requests for YouTube `googlevideo.com` URLs
/// (using `?range=start-end` for iOS/VR/Web/TV clients and `Range:` headers for `c=ANDROID`).
class YouTubeChunkProxy {
  YouTubeChunkProxy._();
  static final YouTubeChunkProxy instance = YouTubeChunkProxy._();

  static const int chunkSizeBytes = 512 * 1024;
  static const int largeChunkSizeBytes = 1024 * 1024;
  static const int _maxEntries = 64;
  static const int _maxProbePrefixes = 8;
  static const Duration _headerTimeout = Duration(seconds: 10);
  static const Duration _bodyIdleTimeout = Duration(seconds: 15);
  static const Duration _retryDelay = Duration(milliseconds: 300);

  HttpServer? _server;
  Future<HttpServer>? _starting;
  final LinkedHashMap<String, _ProxiedStreamEntry> _entries = LinkedHashMap();
  final LinkedHashMap<String, Uint8List> _probePrefixes = LinkedHashMap();
  int _nextId = 1;
  final http.Client _httpClient = http.Client();

  /// Stores probed leading bytes for [url] so playback at offset 0 starts in 0 ms.
  static void cacheProbePrefix(String url, Uint8List bytes) {
    if (url.isEmpty || bytes.isEmpty) return;
    final prefixes = instance._probePrefixes;
    prefixes.remove(url);
    prefixes[url] = bytes;
    while (prefixes.length > _maxProbePrefixes) {
      prefixes.remove(prefixes.keys.first);
    }
  }

  /// Returns cached probe bytes for [url] if available (for tests/inspection).
  static Uint8List? getProbePrefix(String url) => instance._probePrefixes[url];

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
  static bool usesHeaderRange(String url) =>
      Uri.tryParse(url)?.queryParameters['c']?.toUpperCase() == 'ANDROID';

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
    final server = await _ensureStarted();
    final key = '${_nextId++}';
    _entries[key] = _ProxiedStreamEntry.fromUrl(
      remoteUrl,
      initialPrefix: _probePrefixes[remoteUrl],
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

  Future<int> _resolveMissingContentLength(_ProxiedStreamEntry entry) =>
      _resolveMissingContentLengthImpl(_httpClient, entry);

  bool _isValidRefresh(_ProxiedStreamEntry entry, String candidateUrl) =>
      _isValidRefreshImpl(entry, candidateUrl);

  Future<http.StreamedResponse> _sendChunkRequest(
          _ProxiedStreamEntry entry, int offset, int chunkEnd) =>
      _sendChunkRequestImpl(_httpClient, entry, offset, chunkEnd);

  Future<_PrefetchResult> _prefetchChunk(
          _ProxiedStreamEntry entry, int offset, int chunkEnd) =>
      _prefetchChunkImpl(_httpClient, entry, offset, chunkEnd);

  Future<void> _handleRequest(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    if (segments.length != 2 || segments[0] != 's') {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final entry = _entries.remove(segments[1]);
    if (entry == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    _entries[segments[1]] = entry;
    if (entry.failedForbidden) {
      request.response.statusCode = HttpStatus.forbidden;
      request.response.headers.set(HttpHeaders.contentLengthHeader, 0);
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

    var total = entry.contentLength;
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    var (start, end, isPartial) = parseRangeHeader(rangeHeader, total);
    var responseLength = (end - start) + 1;

    if (request.method == 'HEAD') {
      _writeProxyResponseHeadersImpl(
          request.response, entry, start, end, total, responseLength, isPartial);
      await request.response.close();
      return;
    }

    int offset = start;
    bool headersSent = false;
    bool clientDisconnected = false;
    Future<_PrefetchResult>? prefetchedNext;

    try {
      final prefix = entry.initialPrefix;
      if (start == 0 && prefix != null && prefix.isNotEmpty) {
        final serveLen = responseLength < prefix.length ? responseLength : prefix.length;
        _writeProxyResponseHeadersImpl(
            request.response, entry, start, end, total, responseLength, isPartial);
        headersSent = true;
        request.response.add(serveLen == prefix.length ? prefix : prefix.sublist(0, serveLen));
        await request.response.flush();
        offset = serveLen;
      }

      while (offset <= end && !clientDisconnected) {
        var chunkEnd = _chunkEndForImpl(offset, start, end);
        bool chunkDone = false;
        bool retriedChunk = false;
        int lastStatus = HttpStatus.badGateway;

        while (!chunkDone && !clientDisconnected) {
          int chunkBytesWritten = 0;
          try {
            final pending = prefetchedNext;
            prefetchedNext = null;
            final http.StreamedResponse streamed;
            if (pending != null) {
              final res = await pending;
              if (res.error != null) {
                Error.throwWithStackTrace(res.error!, res.stackTrace!);
              }
              streamed = res.response!;
            } else {
              streamed = await _sendChunkRequest(entry, offset, chunkEnd);
            }
            lastStatus = streamed.statusCode;

            if (!entry.loggedStart) {
              entry.loggedStart = true;
              final cTag = Uri.tryParse(entry.remoteUrl)?.queryParameters['c'] ?? '-';
              AppLogger.log(
                'YouTubeChunkProxy',
                'Stream start c=$cTag itag=${entry.itag.isEmpty ? '-' : entry.itag} clen=${entry.contentLength} firstChunk=$lastStatus',
              );
            }

            if (lastStatus == HttpStatus.forbidden) {
              final cTag = Uri.tryParse(entry.remoteUrl)?.queryParameters['c'];
              if (cTag != null && cTag.isNotEmpty) {
                DynamicScraperConfigService.reportClientFailure(cTag, 'Chunk HTTP 403 at $offset');
              }
              try {
                await streamed.stream.drain<void>();
              } catch (e) { AppLogger.debug('YouTubeChunkProxy', 'Drain notice: $e'); }
              if (!entry.refreshUsed && entry.onRefreshUrl != null) {
                entry.refreshUsed = true;
                final refreshed = await entry.onRefreshUrl!.call();
                final allowSwitch = !headersSent && offset == 0;
                if (refreshed != null &&
                    _isChunkableHttpUrlImpl(refreshed) &&
                    (allowSwitch || _isValidRefresh(entry, refreshed))) {
                  if (allowSwitch) {
                    entry.applyUrl(refreshed);
                    if (entry.contentLength <= 0) await _resolveMissingContentLength(entry);
                    if (entry.contentLength <= 0) break;
                    total = entry.contentLength;
                    (start, end, isPartial) = parseRangeHeader(rangeHeader, total);
                    responseLength = (end - start) + 1;
                    offset = start;
                    chunkEnd = _chunkEndForImpl(offset, start, end);
                    chunkDone = false;
                    retriedChunk = false;
                  } else {
                    entry.remoteUrl = refreshed;
                  }
                  AppLogger.log('YouTubeChunkProxy', 'refresh used for itag=${entry.itag}');
                  continue;
                }
                final reason = refreshed == null ? 'unavailable (null)' : 'rejected (itag/clen mismatch)';
                AppLogger.log('YouTubeChunkProxy', 'refresh $reason for itag=${entry.itag}',
                    level: LogLevel.warn);
              }
              entry.failedForbidden = true;
              break;
            }

            if (lastStatus != HttpStatus.ok && lastStatus != HttpStatus.partialContent) {
              AppLogger.log(
                  'YouTubeChunkProxy',
                  'Chunk HTTP $lastStatus for range $offset-$chunkEnd (c=${Uri.tryParse(entry.remoteUrl)?.queryParameters['c'] ?? '-'})',
                  level: LogLevel.warn);
              try {
                await streamed.stream.drain<void>();
              } catch (e) { AppLogger.debug('YouTubeChunkProxy', 'Retry drain notice: $e'); }
              if (!retriedChunk) {
                retriedChunk = true;
                AppLogger.log('YouTubeChunkProxy', 'retry used for range $offset-$chunkEnd');
                await Future<void>.delayed(_retryDelay);
                continue;
              }
              break;
            }

            if (!headersSent) {
              _writeProxyResponseHeadersImpl(
                request.response,
                entry,
                start,
                end,
                total,
                responseLength,
                isPartial,
              );
              headersSent = true;
            }

            // Pipeline the next chunk request while streaming the current chunk.
            final nextOffset = chunkEnd + 1;
            if (nextOffset <= end) {
              final nextEnd = _chunkEndForImpl(nextOffset, start, end);
              prefetchedNext = _prefetchChunk(entry, nextOffset, nextEnd);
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
            await _drainQuietlyImpl(prefetchedNext);
            prefetchedNext = null;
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
        } catch (e2) { AppLogger.debug('YouTubeChunkProxy', 'Error response notice: $e2'); }
      }
    } finally {
      await _drainQuietlyImpl(prefetchedNext);
      try {
        await request.response.close();
      } catch (e) { AppLogger.debug('YouTubeChunkProxy', 'Response close notice: $e'); }
    }
  }

  /// Stops the loopback server and clears cached stream entries.
  Future<void> dispose() async {
    _entries.clear();
    _probePrefixes.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }
}
