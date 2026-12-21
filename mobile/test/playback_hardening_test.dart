import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/logic/stream_resolver.dart';
import 'package:paatu_padava_mobile/ui/widgets/player/player_scrubber.dart';

void main() {
  group('PlayerScrubber.resolveTotalDuration', () {
    final song = Song(
      id: 'p7Gqq9Vvz4g',
      title: 'Un kannae ayiram kadha pesudhae',
      artist: 'MS sharan',
      album: '',
      coverUrl: '',
      duration: 210,
      source: 'youtube',
    );

    test('ignores stale player.duration when activeMediaId belongs to previous track', () {
      final d = PlayerScrubber.resolveTotalDuration(
        song: song,
        playerDuration: const Duration(seconds: 144),
        activeMediaId: 'e3J4obdALQw',
        processingState: ProcessingState.ready,
      );
      expect(d, equals(const Duration(seconds: 210)));
    });

    test('uses player.duration when activeMediaId matches song and player is not idle', () {
      final d = PlayerScrubber.resolveTotalDuration(
        song: song,
        playerDuration: const Duration(seconds: 198),
        activeMediaId: 'p7Gqq9Vvz4g',
        processingState: ProcessingState.ready,
      );
      expect(d, equals(const Duration(seconds: 198)));
    });
  });

  group('DefaultStreamResolver.waitForIdleResolution', () {
    test('completes immediately when no resolution is active', () async {
      expect(DefaultStreamResolver.isResolving, isFalse);
      await DefaultStreamResolver.waitForIdleResolution(
        maxWait: const Duration(milliseconds: 50),
      );
    });
  });
}
