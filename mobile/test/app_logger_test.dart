import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/platform/app_logger.dart';

void main() {
  group('AppLogger ring buffer and persistence', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('app_logger_test_');
      await AppLogger.init(baseDir: tempDir);
      await AppLogger.clearLog();
    });

    tearDown(() async {
      await AppLogger.clearLog();
      await AppLogger.dispose();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('getLogContent includes recent info/warn/error runtime trace immediately', () async {
      AppLogger.info('YouTubeChunkProxy', 'Stream start c=IOS itag=140');
      AppLogger.warn('ExoPlayerDiagnostic', 'HTTP 403 on chunk');

      final content = await AppLogger.getLogContent();
      expect(content, contains('RECENT RUNTIME TRACE'));
      expect(content, contains('Stream start c=IOS itag=140'));
      expect(content, contains('HTTP 403 on chunk'));
    });

    test('ring buffer stays bounded and clearLog empties both buffer and file', () async {
      for (int i = 0; i < 270; i++) {
        AppLogger.info('TestTag', 'event_$i');
      }
      final trace = AppLogger.recentRuntimeTrace;
      expect(trace.length, equals(250));
      expect(trace.any((l) => l.contains('event_0\n')), isFalse);
      expect(trace.last, contains('event_269'));

      await AppLogger.clearLog();
      final afterClear = await AppLogger.getLogContent();
      expect(AppLogger.recentRuntimeTrace, isEmpty);
      expect(afterClear, isNot(contains('event_269')));
    });
  });
}
