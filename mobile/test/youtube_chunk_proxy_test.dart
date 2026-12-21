import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/youtube/youtube_chunk_proxy.dart';

void main() {
  tearDown(() async {
    await YouTubeChunkProxy.instance.dispose();
  });

  group('YouTubeChunkProxy', () {
    test('buildChunkUri sets inclusive range query param while preserving signature', () {
      const raw =
          'https://rr1---sn.googlevideo.com/videoplayback?itag=140&c=IOS&sig=abc123&clen=2332383';
      final uri = YouTubeChunkProxy.buildChunkUri(raw, 0, 524287);
      expect(uri.queryParameters['range'], equals('0-524287'));
      expect(uri.queryParameters['sig'], equals('abc123'));
      expect(uri.queryParameters['c'], equals('IOS'));
    });

    test('parseRangeHeader handles open-ended, bounded, seek, and missing headers', () {
      expect(YouTubeChunkProxy.parseRangeHeader(null, 1000), equals((0, 999, false)));
      expect(YouTubeChunkProxy.parseRangeHeader('bytes=0-', 1000), equals((0, 999, true)));
      expect(YouTubeChunkProxy.parseRangeHeader('bytes=100-500', 1000), equals((100, 500, true)));
      expect(YouTubeChunkProxy.parseRangeHeader('bytes=250-', 1000), equals((250, 999, true)));
    });

    test('registers loopback URL and serves Range HEAD response headers', () async {
      const remote =
          'https://rr1---sn.googlevideo.com/videoplayback?itag=140&c=IOS&clen=2332383';
      final proxied = await YouTubeChunkProxy.instance.registerStream(remote);
      expect(proxied, startsWith('http://127.0.0.1:'));

      final client = HttpClient();
      try {
        final req = await client.openUrl('HEAD', Uri.parse(proxied));
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
        final res = await req.close();
        expect(res.statusCode, equals(HttpStatus.partialContent));
        expect(res.headers.value(HttpHeaders.acceptRangesHeader), equals('bytes'));
        expect(
          res.headers.value(HttpHeaders.contentRangeHeader),
          equals('bytes 0-2332382/2332383'),
        );
        expect(res.contentLength, equals(2332383));
      } finally {
        client.close();
      }
    });

    test('GET returns upstream HTTP 403 instead of 200/206 with 0 bytes on first-chunk failure', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
      });

      try {
        final remote =
            'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=IOS&clen=2332383';
        final proxied = await YouTubeChunkProxy.instance.registerStream(remote);

        final client = HttpClient();
        try {
          final req = await client.openUrl('GET', Uri.parse(proxied));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
          final res = await req.close();
          expect(res.statusCode, equals(HttpStatus.forbidden));
          expect(res.contentLength, equals(0));
        } finally {
          client.close();
        }
      } finally {
        await upstream.close(force: true);
      }
    });

    test('wrapIfNeeded wraps adaptive googlevideo URLs for all clients and skips HLS/non-googlevideo', () async {
      const hls = 'https://manifest.googlevideo.com/api/manifest/hls_variant/foo.m3u8';
      const saavn = 'https://aac.saavncdn.com/123/song_320.mp4';
      const vr = 'https://rr1---sn.googlevideo.com/videoplayback?itag=140&c=ANDROID_VR&clen=1000';
      const web = 'https://rr1---sn.googlevideo.com/videoplayback?itag=251&c=WEB_REMIX&clen=1000';

      expect(await YouTubeChunkProxy.wrapIfNeeded(hls), equals(hls));
      expect(await YouTubeChunkProxy.wrapIfNeeded(saavn), equals(saavn));
      expect(await YouTubeChunkProxy.wrapIfNeeded(vr), startsWith('http://127.0.0.1:'));
      expect(await YouTubeChunkProxy.wrapIfNeeded(web), startsWith('http://127.0.0.1:'));
    });

    test('c=ANDROID uses Range header instead of range query param', () {
      const androidUrl = 'https://rr1---sn.googlevideo.com/videoplayback?itag=140&c=ANDROID&clen=1000';
      final uri = YouTubeChunkProxy.buildChunkUri(androidUrl, 0, 1023);
      final headers = YouTubeChunkProxy.buildChunkHeaders(androidUrl, 0, 1023);

      expect(uri.queryParameters.containsKey('range'), isFalse);
      expect(headers[HttpHeaders.rangeHeader], equals('bytes=0-1023'));
    });

    test('GET retries once on transient 500 and serves full payload', () async {
      int hits = 0;
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        hits++;
        if (hits == 1) {
          req.response.statusCode = HttpStatus.internalServerError;
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.add([1, 2, 3, 4, 5]);
        await req.response.close();
      });

      try {
        final remote = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=ANDROID_VR&clen=5';
        final proxied = await YouTubeChunkProxy.instance.registerStream(remote);
        final client = HttpClient();
        try {
          final req = await client.openUrl('GET', Uri.parse(proxied));
          final res = await req.close();
          final body = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
          expect(res.statusCode, equals(HttpStatus.ok));
          expect(body, equals([1, 2, 3, 4, 5]));
          expect(hits, equals(2));
        } finally {
          client.close();
        }
      } finally {
        await upstream.close(force: true);
      }
    });

    test('GET refreshes URL on 403 when itag and clen match', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        if (req.uri.queryParameters['token'] == 'fresh') {
          req.response.statusCode = HttpStatus.ok;
          req.response.add([9, 8, 7]);
        } else {
          req.response.statusCode = HttpStatus.forbidden;
        }
        await req.response.close();
      });

      try {
        final stale = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=IOS&clen=3&token=old';
        final fresh = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=IOS&clen=3&token=fresh';
        final proxied = await YouTubeChunkProxy.instance.registerStream(
          stale,
          onRefreshUrl: () async => fresh,
        );
        final client = HttpClient();
        try {
          final req = await client.openUrl('GET', Uri.parse(proxied));
          final res = await req.close();
          final body = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
          expect(res.statusCode, equals(HttpStatus.ok));
          expect(body, equals([9, 8, 7]));
        } finally {
          client.close();
        }
      } finally {
        await upstream.close(force: true);
      }
    });

    test('GET rejects 403 refresh when itag or clen mismatches', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
      });

      try {
        final stale = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=IOS&clen=3';
        final mismatched = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=251&c=IOS&clen=999';
        final proxied = await YouTubeChunkProxy.instance.registerStream(
          stale,
          onRefreshUrl: () async => mismatched,
        );
        final client = HttpClient();
        try {
          final req = await client.openUrl('GET', Uri.parse(proxied));
          final res = await req.close();
          expect(res.statusCode, equals(HttpStatus.forbidden));
        } finally {
          client.close();
        }
      } finally {
        await upstream.close(force: true);
      }
    });

    test('GET allows itag/clen switch on initial 403 before headers are sent', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        if (req.uri.queryParameters['itag'] == '251') {
          req.response.statusCode = HttpStatus.ok;
          req.response.add([11, 22, 33, 44, 55]);
        } else {
          req.response.statusCode = HttpStatus.forbidden;
        }
        await req.response.close();
      });

      try {
        final stale = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=IOS&clen=3';
        final switched = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=251&c=ANDROID_VR&clen=5';
        final proxied = await YouTubeChunkProxy.instance.registerStream(
          stale,
          onRefreshUrl: () async => switched,
        );
        final client = HttpClient();
        try {
          final req = await client.openUrl('GET', Uri.parse(proxied));
          final res = await req.close();
          final body = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
          expect(res.statusCode, equals(HttpStatus.ok));
          expect(res.headers.value(HttpHeaders.contentTypeHeader), equals('audio/webm'));
          expect(body, equals([11, 22, 33, 44, 55]));
        } finally {
          client.close();
        }
      } finally {
        await upstream.close(force: true);
      }
    });

    test('GET resolves missing clen via Content-Range probe', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final range = req.uri.queryParameters['range'];
        if (range == '0-1') {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-1/4');
          req.response.add([0, 0]);
        } else {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-3/4');
          req.response.add([10, 20, 30, 40]);
        }
        await req.response.close();
      });

      try {
        final noClen = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=ANDROID_VR';
        final proxied = await YouTubeChunkProxy.instance.registerStream(noClen);
        final client = HttpClient();
        try {
          final req = await client.openUrl('GET', Uri.parse(proxied));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
          final res = await req.close();
          final body = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
          expect(res.statusCode, equals(HttpStatus.partialContent));
          expect(body, equals([10, 20, 30, 40]));
        } finally {
          client.close();
        }
      } finally {
        await upstream.close(force: true);
      }
    });

    test('GET serves cached probe prefix immediately at offset 0 and fetches remainder', () async {
      final requestedRanges = <String>[];
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final range = req.uri.queryParameters['range'] ?? '';
        requestedRanges.add(range);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.add([4, 5, 6]);
        await req.response.close();
      });

      try {
        final remote = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=IOS&clen=6';
        YouTubeChunkProxy.cacheProbePrefix(remote, Uint8List.fromList([1, 2, 3]));
        final proxied = await YouTubeChunkProxy.instance.registerStream(remote);

        final client = HttpClient();
        try {
          final req = await client.openUrl('GET', Uri.parse(proxied));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
          final res = await req.close();
          final body = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
          expect(res.statusCode, equals(HttpStatus.partialContent));
          expect(body, equals([1, 2, 3, 4, 5, 6]));
          expect(requestedRanges, equals(['3-5']));
        } finally {
          client.close();
        }
      } finally {
        await upstream.close(force: true);
      }
    });

    test('GET pipelines 512KB first chunk then 1MB subsequent chunks', () async {
      final requestedRanges = <String>[];
      const totalSize = 600 * 1024;
      final payload = Uint8List.fromList(List<int>.generate(totalSize, (i) => i & 0xFF));
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final range = req.uri.queryParameters['range'] ?? '';
        requestedRanges.add(range);
        final parts = range.split('-');
        final start = int.parse(parts[0]);
        final end = int.parse(parts[1]);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      });

      try {
        final remote =
            'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=ANDROID_VR&clen=$totalSize';
        final proxied = await YouTubeChunkProxy.instance.registerStream(remote);

        final client = HttpClient();
        try {
          final req = await client.openUrl('GET', Uri.parse(proxied));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
          final res = await req.close();
          final body = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
          expect(body.length, equals(totalSize));
          expect(body, equals(payload));
          expect(requestedRanges, equals(['0-524287', '524288-${totalSize - 1}']));
        } finally {
          client.close();
        }
      } finally {
        await upstream.close(force: true);
      }
    });

    test('GET fails fast on subsequent requests after unrecoverable 403 without hitting upstream again', () async {
      int upstreamHits = 0;
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        upstreamHits++;
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
      });

      try {
        final remote = 'http://127.0.0.1:${upstream.port}/videoplayback?itag=140&c=IOS&clen=1000';
        final proxied = await YouTubeChunkProxy.instance.registerStream(remote);

        final client = HttpClient();
        try {
          final req1 = await client.openUrl('GET', Uri.parse(proxied));
          final res1 = await req1.close();
          await res1.drain<void>();
          expect(res1.statusCode, equals(HttpStatus.forbidden));

          final req2 = await client.openUrl('GET', Uri.parse(proxied));
          final res2 = await req2.close();
          await res2.drain<void>();
          expect(res2.statusCode, equals(HttpStatus.forbidden));
          expect(upstreamHits, equals(1));
        } finally {
          client.close();
        }
      } finally {
        await upstream.close(force: true);
      }
    });
  });
}
