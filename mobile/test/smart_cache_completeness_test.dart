import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/storage/smart_cache_service.dart';

void main() {
  group('SmartCacheService.isCacheFileComplete', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('smart_cache_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('rejects truncated cache file when .size sidecar expects more bytes', () async {
      final audioFile = File('${tempDir.path}/cache_test_song_1.mp4');
      await audioFile.writeAsBytes(List<int>.filled(120 * 1024, 1));
      await File('${audioFile.path}.size').writeAsString('${250 * 1024}');

      expect(
        SmartCacheService.instance.isCacheFileComplete('test_song_1', audioFile),
        isFalse,
      );
    });

    test('accepts cache file when byte length matches .size sidecar', () async {
      const expectedBytes = 150 * 1024;
      final audioFile = File('${tempDir.path}/cache_test_song_2.mp4');
      await audioFile.writeAsBytes(List<int>.filled(expectedBytes, 2));
      await File('${audioFile.path}.size').writeAsString('$expectedBytes');

      expect(
        SmartCacheService.instance.isCacheFileComplete('test_song_2', audioFile),
        isTrue,
      );
    });
  });
}
