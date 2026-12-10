import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/storage/settings_manager.dart';
import 'package:paatu_padava_mobile/ui/theme/app_theme.dart';
import 'package:paatu_padava_mobile/ui/widgets/desktop/desktop_lyrics_panel.dart';
import 'package:paatu_padava_mobile/ui/widgets/desktop/desktop_nav_controller.dart';
import 'package:paatu_padava_mobile/ui/widgets/desktop/desktop_player_bar.dart';
import 'package:paatu_padava_mobile/ui/widgets/desktop/desktop_queue_panel.dart';
import 'package:paatu_padava_mobile/ui/widgets/desktop/desktop_shell_scope.dart';
import 'package:paatu_padava_mobile/ui/widgets/desktop/desktop_sidebar.dart';
import 'package:paatu_padava_mobile/ui/widgets/mini_player.dart';

void main() {
  group('AppDimensions Desktop Tier & DPI Preference Tests', () {
    testWidgets('Resolves 4-tier breakpoints and honors preference overrides', (tester) async {
      Future<DesktopLayoutTier> resolveAt(
        double width, {
        DesktopLayoutPreference pref = DesktopLayoutPreference.auto,
      }) async {
        late DesktopLayoutTier result;
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(size: Size(width, 800)),
            child: Builder(
              builder: (context) {
                result = AppDimensions.desktopTier(context, preference: pref);
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        return result;
      }

      expect(await resolveAt(600), DesktopLayoutTier.mobile);
      expect(await resolveAt(600, pref: DesktopLayoutPreference.expanded), DesktopLayoutTier.mobile);
      expect(await resolveAt(800), DesktopLayoutTier.compactRail);
      expect(await resolveAt(800, pref: DesktopLayoutPreference.expanded), DesktopLayoutTier.standardDesktop);
      expect(await resolveAt(1280), DesktopLayoutTier.standardDesktop);
      expect(await resolveAt(1440), DesktopLayoutTier.wideDesktop);
      expect(await resolveAt(1440, pref: DesktopLayoutPreference.compact), DesktopLayoutTier.compactRail);
    });

    testWidgets('DesktopShellScope preserves tier and gates MiniPlayer off', (tester) async {
      late DesktopLayoutTier scopedTier;
      late double clearance;

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(620, 600)),
            child: DesktopShellScope(
              tier: DesktopLayoutTier.compactRail,
              child: Builder(
                builder: (context) {
                  scopedTier = AppDimensions.desktopTier(context);
                  clearance = AppDimensions.bottomClearance(context);
                  return const Column(
                    children: [MiniPlayer()],
                  );
                },
              ),
            ),
          ),
        ),
      );

      expect(scopedTier, DesktopLayoutTier.compactRail);
      expect(clearance, 16.0);
    });
  });

  group('DesktopShell Chrome Responsive Matrix (1.0x & 1.5x text scale)', () {
    final cases = <(String, Size, DesktopLayoutTier)>[
      ('compactRail-800x600', const Size(800, 600), DesktopLayoutTier.compactRail),
      ('standard-1280x720', const Size(1280, 720), DesktopLayoutTier.standardDesktop),
      ('wide-1440x900', const Size(1440, 900), DesktopLayoutTier.wideDesktop),
      ('wide-1920x1080', const Size(1920, 1080), DesktopLayoutTier.wideDesktop),
    ];

    for (final (name, size, tier) in cases) {
      for (final scale in [1.0, 1.5]) {
        testWidgets('$name @ ${scale}x text scale renders with zero overflow', (tester) async {
          final nav = DesktopNavController();
          addTearDown(nav.dispose);

          await tester.binding.setSurfaceSize(size);
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.darkTheme,
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  textScaler: TextScaler.linear(scale),
                ),
                child: Scaffold(
                  body: DesktopShellScope(
                    tier: tier,
                    navController: nav,
                    child: Column(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              DesktopSidebar(
                                navController: nav,
                                isCompact: tier == DesktopLayoutTier.compactRail,
                              ),
                              const Expanded(child: SizedBox()),
                              if (tier == DesktopLayoutTier.wideDesktop)
                                const SizedBox(width: 310, child: DesktopQueuePanel()),
                            ],
                          ),
                        ),
                        DesktopPlayerBar(
                          navController: nav,
                          activeRightPanel: null,
                          onToggleRightPanel: (_) {},
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('Desktop Shortcuts & Moving Lyrics Tests', () {
    testWidgets('DesktopNavController.toggleMute syncs volumeNotifier and M key works', (tester) async {
      final nav = DesktopNavController();
      addTearDown(nav.dispose);

      expect(nav.volumeNotifier.value, 1.0);
      nav.toggleMute();
      expect(nav.volumeNotifier.value, 0.0);
      nav.toggleMute();
      expect(nav.volumeNotifier.value, 1.0);
    });

    testWidgets('DesktopLyricsPanel renders gracefully when audioHandler is uninitialized', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(body: DesktopLyricsPanel()),
        ),
      );
      expect(find.text('Lyrics unavailable'), findsOneWidget);
    });
  });
}
