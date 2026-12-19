import 'dart:io';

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
  });
}
