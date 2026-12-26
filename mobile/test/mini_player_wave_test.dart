import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/ui/widgets/player/mini_player_backdrop.dart';
import 'package:paatu_padava_mobile/ui/widgets/player/mini_player_wave.dart';

void main() {
  testWidgets('MiniPlayerWave hides when paused and renders when playing',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              MiniPlayerWave(isPlaying: false),
              Expanded(child: Text('Track Title')),
            ],
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('mini_player_wave_paint')), findsNothing);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              MiniPlayerWave(isPlaying: true),
              Expanded(child: Text('Track Title')),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));

    expect(find.byKey(const ValueKey('mini_player_wave_paint')), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              MiniPlayerWave(isPlaying: false),
              Expanded(child: Text('Track Title')),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('mini_player_wave_paint')), findsNothing);
  });

  testWidgets('MiniPlayerBackdrop renders cleanly inside mini-player bounds',
      (tester) async {
    final song = Song(
      id: 'test_backdrop',
      title: 'Test Song',
      artist: 'Test Artist',
      coverUrl: '',
      duration: 180,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 336,
              height: 66,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: MiniPlayerBackdrop(song: song),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(MiniPlayerBackdrop), findsOneWidget);
  });
}
