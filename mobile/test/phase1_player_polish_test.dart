import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/audio/equalizer_service.dart';
import 'package:paatu_padava_mobile/services/storage/settings_manager.dart';
import 'package:paatu_padava_mobile/services/storage/favorites_manager.dart';
import 'package:paatu_padava_mobile/services/youtube_client.dart';
import 'package:paatu_padava_mobile/ui/widgets/player/equalizer_curve_canvas.dart';
import 'package:paatu_padava_mobile/ui/widgets/swipeable_song_tile.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('paatu_phase1_test_');
    Hive.init(tempDir.path);
    await Hive.openBox(SettingsManager.boxName);
    await Hive.openBox(FavoritesManager.boxName);
    await FavoritesManager.init();
    await SettingsManager.init();
  });

  tearDown(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Equalizer Expanded Presets & DSP Hardware Controls Tests', () {
    test('SettingsManager includes all expanded presets (Acoustic, Vocal Booster, Deep, etc.)', () {
      expect(SettingsManager.presets.containsKey('flat'), isTrue);
      expect(SettingsManager.presets.containsKey('bass_boost'), isTrue);
      expect(SettingsManager.presets.containsKey('bass_treble'), isTrue);
      expect(SettingsManager.presets.containsKey('acoustic'), isTrue);
      expect(SettingsManager.presets.containsKey('electronic'), isTrue);
      expect(SettingsManager.presets.containsKey('rock'), isTrue);
      expect(SettingsManager.presets.containsKey('pop'), isTrue);
      expect(SettingsManager.presets.containsKey('classical'), isTrue);
      expect(SettingsManager.presets.containsKey('hip_hop'), isTrue);
      expect(SettingsManager.presets.containsKey('vocal_booster'), isTrue);
      expect(SettingsManager.presets.containsKey('deep'), isTrue);
      expect(SettingsManager.presets.containsKey('3d_concert'), isTrue);
      expect(SettingsManager.presets.containsKey('tamil_melody'), isTrue);

      // Verify band count for each preset is 10
      for (final preset in SettingsManager.presets.values) {
        expect(preset.length, equals(10));
      }
    });

    test('Selecting preset updates eqPresetNotifier and eqBandsNotifier', () async {
      await SettingsManager.setEqPreset('acoustic');
      expect(SettingsManager.eqPreset, equals('acoustic'));
      expect(SettingsManager.eqBands, equals(SettingsManager.presets['acoustic']));

      await SettingsManager.setEqPreset('vocal_booster');
      expect(SettingsManager.eqPreset, equals('vocal_booster'));
      expect(SettingsManager.eqBands, equals(SettingsManager.presets['vocal_booster']));
    });

    test('Saving, applying, and deleting custom EQ presets persists in Hive', () async {
      final customBands = [4.0, 3.0, 2.0, 0.0, -1.0, 0.0, 1.0, 2.0, 3.0, 4.0];
      await SettingsManager.saveCustomEqPreset('MyCustomCurve', customBands);

      expect(SettingsManager.customEqPresets.containsKey('MyCustomCurve'), isTrue);
      expect(SettingsManager.customEqPresets['MyCustomCurve'], equals(customBands));
      expect(SettingsManager.eqPreset, equals('custom_MyCustomCurve'));

      // Re-apply flat, then re-apply custom
      await SettingsManager.setEqPreset('flat');
      expect(SettingsManager.eqPreset, equals('flat'));

      await SettingsManager.applyCustomEqPreset('MyCustomCurve');
      expect(SettingsManager.eqPreset, equals('custom_MyCustomCurve'));
      expect(SettingsManager.eqBands, equals(customBands));

      // Delete custom preset
      await SettingsManager.deleteCustomEqPreset('MyCustomCurve');
      expect(SettingsManager.customEqPresets.containsKey('MyCustomCurve'), isFalse);
      expect(SettingsManager.eqPreset, equals('flat'));
    });

    test('BassBoost and Virtualizer settings clamp between 0.0 and 1.0 and persist', () async {
      await SettingsManager.setBassBoost(0.75);
      expect(SettingsManager.bassBoost, equals(0.75));

      await SettingsManager.setVirtualizer(0.60);
      expect(SettingsManager.virtualizer, equals(0.60));

      // Test clamping
      await SettingsManager.setBassBoost(1.5);
      expect(SettingsManager.bassBoost, equals(1.0));

      await SettingsManager.setVirtualizer(-0.5);
      expect(SettingsManager.virtualizer, equals(0.0));
    });

    test('10-band Bass Boost, 3D Spatial, and 5-band hardware interpolation work accurately', () async {
      final flat10 = List.filled(10, 0.0);
      final bassApplied = EqualizerService.calculateEffectiveBands(
        baseBands: flat10,
        bassBoost: 1.0,
      );
      expect(bassApplied[0], greaterThan(4.0)); // 31 Hz sub-bass boost
      expect(bassApplied[3], lessThan(0.0)); // 250 Hz mud cut
      expect(bassApplied[7], lessThan(0.0)); // anti-clipping headroom

      final spatialApplied = EqualizerService.calculateEffectiveBands(
        baseBands: flat10,
        virtualizer: 1.0,
      );
      expect(spatialApplied[6], lessThan(0.0)); // 2 kHz dip
      expect(spatialApplied[9], greaterThan(2.5)); // 16 kHz air

      final hw5 = EqualizerService.interpolateBands(bassApplied, 5);
      expect(hw5.length, equals(5));
      expect(hw5.first, greaterThan(2.0));

      // Legacy 5-band custom preset migrates logarithmically to 10 bands
      await SettingsManager.saveCustomEqPreset('Legacy5', [6.0, 3.0, 0.0, -2.0, 4.0]);
      await SettingsManager.applyCustomEqPreset('Legacy5');
      expect(SettingsManager.eqBands.length, equals(10));
      expect(SettingsManager.eqBands[3], closeTo(EqualizerService.interpolateBands([6.0, 3.0, 0.0, -2.0, 4.0], 10)[3], 0.001));
    });
  });

  group('EqualizerCurveCanvas Widget Tests', () {
    testWidgets('Renders EqualizerCurveCanvas with 5 frequency bands smoothly', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: EqualizerCurveCanvas(
              bands: [5.0, 2.5, 0.0, 3.0, 5.0],
              height: 100,
            ),
          ),
        ),
      );

      expect(find.byType(EqualizerCurveCanvas), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
    });
  });

  group('Swipe-to-Like & SwipeableSongTile Tests', () {
    testWidgets('SwipeableSongTile renders with DismissDirection.horizontal', (tester) async {
      final testSong = Song(
        id: 'test_song_1',
        title: 'Test Track',
        artist: 'Test Artist',
        album: 'Test Album',
        duration: 200,
        coverUrl: '',
        source: 'saavn',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SwipeableSongTile(
              song: testSong,
              queue: [testSong],
            ),
          ),
        ),
      );

      final dismissibleFinder = find.byType(Dismissible);
      expect(dismissibleFinder, findsOneWidget);
      final dismissible = tester.widget<Dismissible>(dismissibleFinder);
      expect(dismissible.direction, equals(DismissDirection.horizontal));
    });

    test('FavoritesManager toggleFavorite correctly toggles state and persists', () async {
      final song = Song(
        id: 'fav_song_1',
        title: 'Favorited Track',
        artist: 'Artist',
        album: 'Album',
        duration: 180,
        coverUrl: '',
      );

      expect(FavoritesManager.isFavorite(song.id), isFalse);

      final added = await FavoritesManager.toggleFavorite(song);
      expect(added, isTrue);
      expect(FavoritesManager.isFavorite(song.id), isTrue);

      final removed = await FavoritesManager.toggleFavorite(song);
      expect(removed, isFalse);
      expect(FavoritesManager.isFavorite(song.id), isFalse);
    });
  });

  group('YouTubeClient Video Resolution Tests', () {
    test('resolveVideoIdForSong resolves 11-char YouTube song IDs directly', () async {
      final ytSong = Song(
        id: 'dQw4w9WgXcQ',
        title: 'Never Gonna Give You Up',
        artist: 'Rick Astley',
        album: 'Whenever You Need Somebody',
        duration: 213,
        coverUrl: '',
        source: 'youtube',
      );

      final videoId = await YouTubeClient.resolveVideoIdForSong(ytSong);
      expect(videoId, equals('dQw4w9WgXcQ'));
    });

    test('resolveVideoIdForSong extracts ID from embedded YouTube URLs in id', () async {
      final ytUrlSong = Song(
        id: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        title: 'Track',
        artist: 'Artist',
        album: 'Album',
        duration: 213,
        coverUrl: '',
        source: 'youtube',
      );

      final videoId = await YouTubeClient.resolveVideoIdForSong(ytUrlSong);
      expect(videoId, equals('dQw4w9WgXcQ'));
    });

    test('resolveVideoIdForSong falls back to YouTube version in versions list', () async {
      final saavnSongWithYtVersion = Song(
        id: 'saavn_track_99',
        title: 'Song With Video Version',
        artist: 'Artist',
        album: 'Album',
        duration: 213,
        coverUrl: '',
        source: 'saavn',
        versions: [
          Song(
            id: 'dQw4w9WgXcQ',
            title: 'Song With Video Version',
            artist: 'Artist',
            album: 'Album',
            duration: 213,
            coverUrl: '',
            source: 'youtube',
          ),
        ],
      );

      final videoId = await YouTubeClient.resolveVideoIdForSong(saavnSongWithYtVersion);
      expect(videoId, equals('dQw4w9WgXcQ'));
    });

    test('extractVideoId and resolveVideoIdForSong handle empty and malformed IDs safely', () async {
      expect(YouTubeClient.extractVideoId(''), isNull);
      expect(YouTubeClient.extractVideoId('short'), isNull);
      expect(YouTubeClient.extractVideoId('https://example.com/watch?v=123'), isNull);

      final emptySong = Song(
        id: '',
        title: '',
        artist: '',
        coverUrl: '',
        source: 'youtube',
      );
      expect(await YouTubeClient.resolveVideoIdForSong(emptySong), isNull);
    });
  });
}
