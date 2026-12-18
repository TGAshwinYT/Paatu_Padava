import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/ui/widgets/player/full_player_track_meta.dart';

void main() {
  Widget wrap(Song song) {
    return MaterialApp(
      home: Scaffold(
        body: FullPlayerTrackMeta(song: song),
      ),
    );
  }

  group('FullPlayerTrackMeta quality badge', () {
    testWidgets('shows STREAM instead of YOUTUBE when streamUrl is empty', (tester) async {
      final song = Song(
        id: 'e3J4obdALQw',
        title: 'Unsweetened Lemonade',
        artist: 'Amélie Farren',
        album: 'YouTube',
        coverUrl: '',
        duration: 180,
        source: 'youtube',
        streamUrl: '',
      );

      await tester.pumpWidget(wrap(song));
      expect(find.text('STREAM'), findsOneWidget);
      expect(find.text('YOUTUBE'), findsNothing);
    });

    testWidgets('shows Saavn bitrate when YouTube track Smart-Replaces to Saavn CDN', (tester) async {
      final song = Song(
        id: 'e3J4obdALQw',
        title: 'Unsweetened Lemonade',
        artist: 'Amélie Farren',
        album: 'Single',
        coverUrl: '',
        duration: 180,
        source: 'youtube',
        streamUrl: 'https://aac.saavncdn.com/123/abc_160.mp4',
      );

      await tester.pumpWidget(wrap(song));
      expect(find.text('160 KBPS • AAC'), findsOneWidget);
      expect(find.text('YOUTUBE'), findsNothing);
    });

    testWidgets('shows YOUTUBE only when playing a verified non-Saavn YouTube stream', (tester) async {
      final song = Song(
        id: 'e3J4obdALQw',
        title: 'Unsweetened Lemonade',
        artist: 'Amélie Farren',
        album: 'YouTube',
        coverUrl: '',
        duration: 180,
        source: 'youtube',
        streamUrl: 'https://rr1---sn-abcd.googlevideo.com/videoplayback?itag=140',
      );

      await tester.pumpWidget(wrap(song));
      expect(find.text('YOUTUBE'), findsOneWidget);
    });

    testWidgets('updates badge when streamUrl changes from unresolved to Saavn and clears on error', (tester) async {
      final unresolved = Song(
        id: 'e3J4obdALQw',
        title: 'Unsweetened Lemonade',
        artist: 'Amélie Farren',
        album: 'YouTube',
        coverUrl: '',
        duration: 180,
        source: 'youtube',
        streamUrl: '',
      );
      await tester.pumpWidget(wrap(unresolved));
      expect(find.text('STREAM'), findsOneWidget);

      final resolvedSaavn = unresolved.copyWith(
        streamUrl: 'https://aac.saavncdn.com/123/abc_320.mp4',
      );
      await tester.pumpWidget(wrap(resolvedSaavn));
      expect(find.text('320 KBPS • HQ'), findsOneWidget);
      expect(find.text('YOUTUBE'), findsNothing);

      final clearedAfterError = resolvedSaavn.copyWith(streamUrl: '');
      await tester.pumpWidget(wrap(clearedAfterError));
      expect(find.text('STREAM'), findsOneWidget);
    });
  });
}
