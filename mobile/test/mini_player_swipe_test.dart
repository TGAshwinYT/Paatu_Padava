import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/audio/player_handler.dart';
import 'package:paatu_padava_mobile/ui/widgets/mini_player.dart';

import 'helpers/layout_harness.dart';

class _SpyAudioHandler extends PaatuAudioHandler {
  int nextCount = 0;
  int prevCount = 0;
  bool? lastForcePreviousTrack;

  @override
  Future<void> skipToNext() async {
    nextCount++;
  }

  @override
  Future<void> skipToPrevious({bool forcePreviousTrack = false}) async {
    prevCount++;
    lastForcePreviousTrack = forcePreviousTrack;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _SpyAudioHandler spyHandler;

  final testSong = Song(
    id: 'mini_swipe_song_1',
    title: 'Anbil Avan (Very Long Song Title For Overflow Verification)',
    artist: 'A.R. Rahman, Chinmayi',
    coverUrl: '',
    duration: 215,
  );

  setUp(() {
    spyHandler = _SpyAudioHandler();
    audioHandler = spyHandler;
    audioHandler.currentSongNotifier.value = testSong;
  });

  tearDown(() async {
    await spyHandler.disposeAudioHandler();
  });

  double currentTranslateX(WidgetTester tester) {
    final translate = tester.widget<Transform>(
      find.byKey(const ValueKey('mini_player_swipe_transform')),
    );
    return translate.transform.getTranslation().x;
  }

  testWidgets('tracks horizontal drag at 0.85x and snaps back without skipping below threshold', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MiniPlayer(hasBottomNav: false),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(currentTranslateX(tester), 0.0);

    final gesture = await tester.startGesture(tester.getCenter(find.byType(MiniPlayer)));
    await gesture.moveBy(const Offset(-20, 0)); // cross kTouchSlop
    await gesture.moveBy(const Offset(-50, 0));
    await tester.pump();

    expect(currentTranslateX(tester), closeTo(-42.5, 2.0));

    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    expect(currentTranslateX(tester), closeTo(0.0, 0.01));
    expect(spyHandler.nextCount, 0);
    expect(spyHandler.prevCount, 0);
  });

  testWidgets('swiping left past 80px skips to next and springs back to 0', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MiniPlayer(hasBottomNav: false),
          ),
        ),
      ),
    );
    await tester.pump();

    // Cross touch slop then drag -140px * 0.85 = -119px (< -110px max threshold on 800dp test viewport)
    final gesture = await tester.startGesture(tester.getCenter(find.byType(MiniPlayer)));
    await gesture.moveBy(const Offset(-20, 0));
    await gesture.moveBy(const Offset(-140, 0));
    await tester.pump();

    expect(currentTranslateX(tester), closeTo(-119.0, 2.0));

    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    expect(spyHandler.nextCount, 1);
    expect(spyHandler.prevCount, 0);
    expect(currentTranslateX(tester), closeTo(0.0, 0.01));
  });

  testWidgets('swiping right past 80px skips to previous and springs back to 0', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MiniPlayer(hasBottomNav: false),
          ),
        ),
      ),
    );
    await tester.pump();

    // Cross touch slop then drag +140px * 0.85 = +119px (> +110px max threshold on 800dp test viewport)
    final gesture = await tester.startGesture(tester.getCenter(find.byType(MiniPlayer)));
    await gesture.moveBy(const Offset(20, 0));
    await gesture.moveBy(const Offset(140, 0));
    await tester.pump();

    expect(currentTranslateX(tester), closeTo(119.0, 2.0));

    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    expect(spyHandler.prevCount, 1);
    expect(spyHandler.lastForcePreviousTrack, isTrue);
    expect(spyHandler.nextCount, 0);
    expect(currentTranslateX(tester), closeTo(0.0, 0.01));
  });

  testWidgets('fling faster than 600 px/s skips even for short distance', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MiniPlayer(hasBottomNav: false),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.fling(find.byType(MiniPlayer), const Offset(-60, 0), 900);
    await tester.pumpAndSettle();

    expect(spyHandler.nextCount, 1);
    expect(currentTranslateX(tester), closeTo(0.0, 0.01));
  });

  testWidgets('drag cancel springs back to 0 without skipping', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MiniPlayer(hasBottomNav: false),
          ),
        ),
      ),
    );
    await tester.pump();

    final gesture = await tester.startGesture(tester.getCenter(find.byType(MiniPlayer)));
    await gesture.moveBy(const Offset(-20, 0));
    await gesture.moveBy(const Offset(-50, 0));
    await tester.pump();
    expect(currentTranslateX(tester), lessThan(-30.0));

    await gesture.cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    expect(currentTranslateX(tester), closeTo(0.0, 0.01));
    expect(spyHandler.nextCount, 0);
    expect(spyHandler.prevCount, 0);
  });

  testWidgets('swipe threshold scales dynamically across 280dp fold-cover and 800dp tablet', (tester) async {
    Future<int> swipe85PxAtWidth(double width) async {
      spyHandler.nextCount = 0;
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: MiniPlayer(hasBottomNav: false),
            ),
          ),
        ),
      );
      await tester.pump();

      // -85px * 0.85 = -72.25px: crosses 64dp threshold on 280dp fold-cover,
      // but stays below 110dp threshold on 800dp tablet.
      final gesture = await tester.startGesture(tester.getCenter(find.byType(MiniPlayer)));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.moveBy(const Offset(-85, 0));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      return spyHandler.nextCount;
    }

    expect(await swipe85PxAtWidth(280), 1);
    expect(await swipe85PxAtWidth(800), 0);
  });

  for (final device in kDevices) {
    for (final scale in kTextScales) {
      testWidgets('MiniPlayer survives ${device.name} @ ${scale}x text scale without layout errors', (tester) async {
        final report = await pumpAndCollectLayoutErrors(
          tester,
          const Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: MiniPlayer(hasBottomNav: false),
            ),
          ),
          device: device,
          textScale: scale,
        );
        expect(report.layoutErrors, isEmpty);
        expect(report.otherErrors, isEmpty);
      });
    }
  }
}
