import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/lyrics_state.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/audio/player_handler.dart';
import 'package:paatu_padava_mobile/ui/screens/player/full_player_screen.dart';
import 'package:paatu_padava_mobile/ui/screens/player/lyrics_screen.dart';
import 'package:paatu_padava_mobile/ui/theme/app_dimensions.dart';
import 'package:paatu_padava_mobile/ui/widgets/auth_dialog.dart';
import 'package:paatu_padava_mobile/ui/widgets/navigation/mobile_landscape_shell.dart';
import 'package:paatu_padava_mobile/ui/widgets/player/full_player_landscape_layout.dart';
import 'package:paatu_padava_mobile/ui/widgets/queue_sheet.dart';

import 'helpers/layout_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final testSong = Song(
    id: 'landscape_test_1',
    title: 'Very Long Song Title For Landscape Overflow Verification',
    artist: 'Artist One, Artist Two, Artist Three',
    coverUrl: '',
    duration: 215,
  );

  final landscapeDevices = kDevices
      .where((d) => d.name == 'small-phone-landscape' || d.name == 'phone-landscape')
      .toList();

  setUp(() {
    audioHandler = PaatuAudioHandler();
    audioHandler.currentSongNotifier.value = testSong;
    audioHandler.currentLyricsNotifier.value = '[00:05.00] Line one\n[00:12.00] Line two';
    audioHandler.lyricsStateNotifier.value =
        const LyricsState.loaded('[00:05.00] Line one\n[00:12.00] Line two');
  });

  tearDown(() async {
    try {
      await audioHandler.stop();
    } catch (_) {}
  });

  testWidgets('AppDimensions classifies phone landscape vs tablet correctly', (tester) async {
    late bool isLandscapeSmall;
    late DesktopLayoutTier tierSmall;

    await pumpAndCollectLayoutErrors(
      tester,
      Builder(
        builder: (context) {
          isLandscapeSmall = AppDimensions.isPhoneLandscape(context);
          tierSmall = AppDimensions.desktopTier(context);
          return const SizedBox.shrink();
        },
      ),
      device: landscapeDevices.first,
    );

    expect(isLandscapeSmall, isTrue);
    expect(tierSmall, DesktopLayoutTier.mobile);
  });

  for (final device in landscapeDevices) {
    for (final scale in kTextScales) {
      testWidgets('MobileLandscapeShell renders cleanly on $device @ ${scale}x', (tester) async {
        final report = await pumpAndCollectLayoutErrors(
          tester,
          MobileLandscapeShell(
            currentIndex: 0,
            onDestinationSelected: (_) {},
            screens: const [
              Center(child: Text('Home Tab')),
              Center(child: Text('Search Tab')),
              Center(child: Text('Library Tab')),
            ],
            offlineBanner: const SizedBox(height: 24, child: Center(child: Text('Offline'))),
          ),
          device: device,
          textScale: scale,
        );
        expect(report.layoutErrors, isEmpty);
      });

      testWidgets('FullPlayerScreen uses landscape 2-col layout cleanly on $device @ ${scale}x',
          (tester) async {
        final report = await pumpAndCollectLayoutErrors(
          tester,
          const FullPlayerScreen(),
          device: device,
          textScale: scale,
        );
        expect(find.byType(FullPlayerLandscapeLayout), findsOneWidget);
        expect(report.layoutErrors, isEmpty);
      });

      testWidgets('LyricsScreen renders cleanly on $device @ ${scale}x', (tester) async {
        final report = await pumpAndCollectLayoutErrors(
          tester,
          LyricsScreen(initialSong: testSong),
          device: device,
          textScale: scale,
        );
        expect(report.layoutErrors, isEmpty);
      });

      testWidgets('AuthDialog renders cleanly on $device @ ${scale}x', (tester) async {
        final report = await pumpAndCollectLayoutErrors(
          tester,
          const Scaffold(body: AuthDialog()),
          device: device,
          textScale: scale,
        );
        expect(report.layoutErrors, isEmpty);
      });

      testWidgets('QueueSheet renders cleanly on $device @ ${scale}x', (tester) async {
        final report = await pumpAndCollectLayoutErrors(
          tester,
          const Scaffold(body: QueueSheet()),
          device: device,
          textScale: scale,
        );
        expect(report.layoutErrors, isEmpty);
      });
    }
  }
}
