import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/storage/playback_persistence_service.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('playback_persist_test_');
    Hive.init(tempDir.path);
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('saveState and loadState hydrate queue, index, position, shuffle, and repeat without streamUrl', () async {
    final queue = List.generate(
      5,
      (i) => Song(
        id: 'track_$i',
        title: 'Track $i',
        artist: 'Artist $i',
        album: 'Album $i',
        duration: 200,
        coverUrl: 'https://example.com/$i.jpg',
        streamUrl: 'https://expired-cdn.example.com/$i.mp4',
        source: 'youtube',
      ),
    );

    await PlaybackPersistenceService.saveState(
      queue: queue,
      index: 3,
      positionMs: 42500,
      shuffleEnabled: true,
      repeatMode: 'all',
    );

    final restored = await PlaybackPersistenceService.loadState();
    expect(restored, isNotNull);
    expect(restored!.queue.length, equals(5));
    expect(restored.index, equals(3));
    expect(restored.queue[restored.index].id, equals('track_3'));
    expect(restored.position, equals(const Duration(milliseconds: 42500)));
    expect(restored.shuffleEnabled, isTrue);
    expect(restored.repeatMode, equals('all'));
    // Signed/expiring stream URLs must not be persisted
    expect(restored.queue[restored.index].streamUrl, isNull);
  });
}
