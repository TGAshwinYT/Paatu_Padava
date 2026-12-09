import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:paatu_padava_mobile/domain/models/home_feed_models.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/storage/playlist_manager.dart';
import 'package:paatu_padava_mobile/services/storage/recent_containers_manager.dart';
import 'package:paatu_padava_mobile/ui/widgets/home/quick_grid_section.dart';

Song _makeSong(String id, String title) => Song(
      id: id,
      title: title,
      artist: 'Anirudh Ravichander',
      album: 'Leo',
      duration: 210,
      coverUrl: '',
      source: 'saavn',
      streamUrl: 'https://example.com/$id.m4a',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('paatu_daily_mix_grid_');
    Hive.init(tempDir.path);
    await RecentContainersManager.init();
    await PlaylistManager.init();
  });

  tearDown(() async {
    await RecentContainersManager.clearAll();
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('recordContainer preserves existing tracks when re-recorded with empty tracks', () async {
    final tracks = [_makeSong('s1', 'Hukum'), _makeSong('s2', 'Badass')];
    await RecentContainersManager.recordContainer(
      id: 'daily_mix_1',
      title: 'Daily Mix 1',
      subtitle: 'Anirudh & more',
      coverUrl: 'https://example.com/mix1.jpg',
      type: 'mix',
      tracks: tracks,
    );

    await RecentContainersManager.recordContainer(
      id: 'daily_mix_1',
      title: 'Daily Mix 1',
      subtitle: 'MIX',
      coverUrl: '',
      type: 'mix',
      tracks: const [],
    );

    final tile = RecentContainersManager.containersNotifier.value
        .firstWhere((t) => t.id == 'daily_mix_1');
    expect(tile.tracks.map((t) => t.id).toList(), ['s1', 's2']);
    expect(tile.coverUrl, 'https://example.com/mix1.jpg');
  });

  test('hydrateMixContainers populates seeded empty mix tiles from live DailyMixes', () async {
    final liveMix = DailyMix(
      index: 1,
      title: 'Daily Mix 1',
      subtitle: 'Anirudh Ravichander, Yuvan',
      coverUrl: 'https://example.com/live_mix1.jpg',
      accentColor: const Color(0xFF10B981),
      tracks: [_makeSong('m1', 'Naa Ready'), _makeSong('m2', 'Ordinary Person')],
    );

    await RecentContainersManager.hydrateMixContainers([liveMix]);

    final tile = RecentContainersManager.containersNotifier.value
        .firstWhere((t) => t.id == 'mix_1');
    expect(tile.tracks, hasLength(2));
    expect(tile.coverUrl, 'https://example.com/live_mix1.jpg');
    expect(tile.subtitle, 'Anirudh Ravichander, Yuvan');
  });

  test('saveDailyMixAsPlaylist persists all Daily Mix tracks into PlaylistManager', () async {
    final tracks = [_makeSong('p1', 'Arabic Kuthu'), _makeSong('p2', 'Vaathi Coming')];
    final saved = await PlaylistManager.saveDailyMixAsPlaylist(
      title: 'Daily Mix 1',
      subtitle: 'Anirudh Hits',
      tracks: tracks,
    );

    expect(saved.title, 'Daily Mix 1 • Anirudh Hits');
    expect(saved.tracks.map((t) => t.id).toList(), ['p1', 'p2']);
    expect(PlaylistManager.getPlaylist(saved.id), isNotNull);
  });

  testWidgets('QuickGridSection opens local UserPlaylist in PlaylistScreen', (tester) async {
    final tracks = [_makeSong('pl1', 'Kaavaalaa')];
    late final UserPlaylist pl;
    await tester.runAsync(() async {
      pl = await PlaylistManager.saveDailyMixAsPlaylist(
        title: 'Daily Mix 2',
        subtitle: 'Kollywood Party',
        tracks: tracks,
      );

      await RecentContainersManager.recordContainer(
        id: pl.id,
        title: pl.title,
        coverUrl: '',
        type: 'playlist',
        tracks: tracks,
      );
    });

    final pushedRoutes = <Route<dynamic>>[];
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [_RecordingNavigatorObserver(pushedRoutes)],
        home: const Scaffold(body: QuickGridSection()),
      ),
    );
    await tester.pump();

    await tester.tap(find.text(pl.title));
    await tester.pump();

    expect(pushedRoutes, hasLength(2)); // initial '/' + pushed PlaylistScreen route
  });

  testWidgets('QuickGridSection opens hydrated Daily Mix tile', (tester) async {
    final liveMix = DailyMix(
      index: 1,
      title: 'Daily Mix 1',
      subtitle: 'Anirudh & Yuvan',
      coverUrl: '',
      accentColor: const Color(0xFF10B981),
      tracks: [_makeSong('dm1', 'Hukum')],
    );

    await tester.runAsync(() async {
      await RecentContainersManager.hydrateMixContainers([liveMix]);
    });

    final pushedRoutes = <Route<dynamic>>[];
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [_RecordingNavigatorObserver(pushedRoutes)],
        home: const Scaffold(body: QuickGridSection()),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Daily Mix 1'));
    await tester.pump();

    expect(pushedRoutes, hasLength(2));
  });
}

class _RecordingNavigatorObserver extends NavigatorObserver {
  final List<Route<dynamic>> routes;
  _RecordingNavigatorObserver(this.routes);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    routes.add(route);
    super.didPush(route, previousRoute);
  }
}
