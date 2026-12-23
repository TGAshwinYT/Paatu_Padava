import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/youtube/youtube_potoken_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    YouTubePoTokenService.setTestMintOverride(null);
  });

  group('YouTubePoTokenService', () {
    test('appendPotIfNeeded appends pot to googlevideo URLs without overwriting', () {
      const base = 'https://rr1---sn-test.googlevideo.com/videoplayback?itag=140&c=IOS';
      final withPot = YouTubePoTokenService.appendPotIfNeeded(base, 'abc_token_123');
      expect(Uri.parse(withPot).queryParameters['pot'], equals('abc_token_123'));
      expect(Uri.parse(withPot).queryParameters['itag'], equals('140'));

      // Preserves existing pot
      final unchanged = YouTubePoTokenService.appendPotIfNeeded(withPot, 'other_token');
      expect(Uri.parse(unchanged).queryParameters['pot'], equals('abc_token_123'));

      // Skips non-googlevideo URLs
      const saavn = 'https://aac.saavncdn.com/123/song.mp4';
      expect(YouTubePoTokenService.appendPotIfNeeded(saavn, 'abc_token_123'), equals(saavn));
    });

    test('getOrMint deduplicates concurrent calls and caches token', () async {
      int calls = 0;
      YouTubePoTokenService.setTestMintOverride((videoId) async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return PoTokenPair(
          poToken: 'pot_$videoId',
          visitorData: 'vd_$videoId',
          fetchedAt: DateTime.now(),
        );
      });

      final results = await Future.wait([
        YouTubePoTokenService.getOrMint(videoId: 'p7Gqq9Vvz4g'),
        YouTubePoTokenService.getOrMint(videoId: 'p7Gqq9Vvz4g'),
      ]);

      expect(calls, equals(1));
      expect(results[0]?.poToken, equals('pot_p7Gqq9Vvz4g'));
      expect(results[1]?.visitorData, equals('vd_p7Gqq9Vvz4g'));
      expect(YouTubePoTokenService.cachedPair?.poToken, equals('pot_p7Gqq9Vvz4g'));

      YouTubePoTokenService.clearCache();
      expect(YouTubePoTokenService.cachedPair, isNull);
    });

    test('getOrMint returns null gracefully on MissingPluginException', () async {
      YouTubePoTokenService.setTestMintOverride(null);
      final pair = await YouTubePoTokenService.getOrMint(videoId: 'p7Gqq9Vvz4g');
      expect(pair, isNull);
    });
  });
}
