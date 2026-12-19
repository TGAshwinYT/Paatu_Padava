import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:paatu_padava_mobile/logic/party_sync_engine.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/services/party/party_lan_accelerator.dart';
import 'package:paatu_padava_mobile/services/party/party_sync_coordinator.dart';
import 'package:paatu_padava_mobile/services/storage/settings_manager.dart';
import 'package:paatu_padava_mobile/ui/widgets/party_mode_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('paatu_party_p1_');
    Hive.init(tempDir.path);
    await SettingsManager.init();
  });

  tearDown(() async {
    PartySyncCoordinator.onJoinerManualPlayAttempted = null;
    await PartySyncCoordinator.leaveParty();
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('PartySync Phases 1-3 Verification', () {
    test('joinParty in Wi-Fi-only mode (no Supabase) starts LAN NTP handshake cleanly', () async {
      final joined = await PartySyncCoordinator.joinParty('SYNC-TEST99', pin: '4321');
      expect(joined, isTrue);
      expect(PartySyncCoordinator.role, PartyRole.joiner);
      expect(PartySyncCoordinator.partyCode, 'SYNC-TEST99');
      expect(PartySyncCoordinator.partyPin, '4321');
      await PartySyncCoordinator.leaveParty();
      expect(PartySyncCoordinator.role, PartyRole.none);
    });

    test('Bluetooth compensation stays consistent between remote play and heartbeat calculations', () {
      const refEpoch = 100000;
      const refPos = 12000;
      const nowEpoch = 103000;
      const btAutoDelay = -140;

      final expectedPlay = ScheduledPlaybackCalculator.calculateExpectedPositionMs(
        referenceHostEpochMs: refEpoch,
        referenceTrackPositionMs: refPos,
        currentLocalEpochMs: nowEpoch,
        clockOffsetMs: 0,
        bluetoothDelayMs: btAutoDelay,
        hardwareLatencyMs: 0,
        isPlaying: true,
      );
      expect(expectedPlay, 14860);

      // Verify invariant across positive BT delay and non-zero clockOffsetMs
      final expectedWithOffset = ScheduledPlaybackCalculator.calculateExpectedPositionMs(
        referenceHostEpochMs: refEpoch,
        referenceTrackPositionMs: refPos,
        currentLocalEpochMs: nowEpoch,
        clockOffsetMs: 250,
        bluetoothDelayMs: 120,
        hardwareLatencyMs: 0,
        isPlaying: true,
      );
      expect(expectedWithOffset - expectedPlay, equals(250 + (120 - btAutoDelay)));

      // Paused playback must stay at referenceTrackPositionMs + btAutoDelay
      final expectedPaused = ScheduledPlaybackCalculator.calculateExpectedPositionMs(
        referenceHostEpochMs: refEpoch,
        referenceTrackPositionMs: refPos,
        currentLocalEpochMs: nowEpoch,
        clockOffsetMs: 250,
        bluetoothDelayMs: btAutoDelay,
        hardwareLatencyMs: 0,
        isPlaying: false,
      );
      expect(expectedPaused, equals(refPos + btAutoDelay));
    });

    test('collaborative queue suggestion validates host role and deduplicates cmdId', () async {
      final song = Song(
        id: 'jam_song_1',
        title: 'Hukum',
        artist: 'Anirudh Ravichander',
        album: 'Jailer',
        duration: 207,
        coverUrl: '',
        source: 'saavn',
        streamUrl: '',
      );

      // Inactive party rejects suggestion
      expect(await PartySyncCoordinator.suggestSongToQueue(song), isFalse);

      // Host accepts and deduplicates sync_queue_add
      final code = await PartySyncCoordinator.startParty(pin: '1234');
      expect(code, isNotNull);
      final payload = {
        'cmdId': 'cmd_jam_1',
        'song': song.toMap(),
      };
      expect(PartySyncCoordinator.handleGuestQueueSuggestionForTest(payload), isTrue);
      expect(PartySyncCoordinator.handleGuestQueueSuggestionForTest(payload), isFalse);
    });

    testWidgets('PartyModeSheet renders without overflow at 360x640 dp with 1.5x text scale', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 640),
              textScaler: TextScaler.linear(1.5),
            ),
            child: const Scaffold(
              body: PartyModeSheet(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Listen Together (Party Mode)'), findsOneWidget);
      expect(find.text('Start Party as Host'), findsOneWidget);
      expect(find.text('Join Party'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('sync_queue with queue payload is accepted on matching seq and lanBindErrorNotifier resets on stop', () async {
      // Seed seq = 10 with an initial event
      expect(
        PartySyncCoordinator.shouldProcessEventForTest('sync_heartbeat', {'seq': 10}),
        isTrue,
      );
      // Duplicate heartbeat without payload on seq 10 is dropped
      expect(
        PartySyncCoordinator.shouldProcessEventForTest('sync_heartbeat', {'seq': 10}),
        isFalse,
      );
      // sync_queue carrying queue list on seq 10 is accepted (not dropped as !hasPayload)
      expect(
        PartySyncCoordinator.shouldProcessEventForTest(
          'sync_queue',
          {'seq': 10, 'queue': [{'id': 'q1', 'title': 'Song 1', 'artist': 'Artist'}]},
        ),
        isTrue,
      );

      PartyLanAccelerator.lanBindErrorNotifier.value = 'LAN unavailable (cloud sync active)';
      await PartyLanAccelerator.stop();
      expect(PartyLanAccelerator.lanBindErrorNotifier.value, isNull);
    });
  });
}
