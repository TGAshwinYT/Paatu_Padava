import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:paatu_padava_mobile/services/audio/device_connect_coordinator.dart';
import 'package:paatu_padava_mobile/services/audio/ear_balance_controller.dart';
import 'package:paatu_padava_mobile/services/audio/ear_balance_route_resolver.dart';
import 'package:paatu_padava_mobile/services/storage/settings_manager.dart';
import 'package:paatu_padava_mobile/ui/widgets/player/stereo_balance_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late ConnectedDevice prevDevice;

  setUp(() async {
    prevDevice = DeviceConnectCoordinator.instance.currentDeviceNotifier.value;
    tempDir = await Directory.systemTemp.createTemp('pp_ear_bal_test_');
    Hive.init(tempDir.path);
    await SettingsManager.init();
    EarBalanceController.instance.init();
  });

  tearDown(() async {
    DeviceConnectCoordinator.instance.currentDeviceNotifier.value = prevDevice;
    EarBalanceController.instance.dispose();
    await Hive.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('EarBalanceRouteResolver & Per-Device Profiles', () {
    test('separates two AirPods pairs by device id hash and isolates profiles', () async {
      const airpodsOld = ConnectedDevice(
        id: 'AA:BB:CC:11:22:33',
        name: 'AirPods Pro',
        type: DeviceType.speaker,
        protocol: ConnectionProtocol.local,
        status: 'Connected • Bluetooth Active',
      );
      const airpodsNew = ConnectedDevice(
        id: 'DD:EE:FF:44:55:66',
        name: 'AirPods Pro',
        type: DeviceType.speaker,
        protocol: ConnectionProtocol.local,
        status: 'Connected • Bluetooth Active',
      );

      final rOld = EarBalanceRouteResolver.resolve(airpodsOld);
      final rNew = EarBalanceRouteResolver.resolve(airpodsNew);

      expect(rOld.isHeadphones, isTrue);
      expect(rNew.isHeadphones, isTrue);
      expect(rOld.deviceKey, isNot(equals(rNew.deviceKey)));

      await SettingsManager.setHeadphoneBalanceDb(rOld.deviceKey, 8.0);
      await SettingsManager.setHeadphoneBalanceDb(rNew.deviceKey, 0.0);

      DeviceConnectCoordinator.instance.currentDeviceNotifier.value = airpodsOld;
      await EarBalanceController.instance.refreshNow();
      expect(EarBalanceController.instance.effectiveBalanceDbNotifier.value, equals(8.0));

      // Switching to phone speaker snaps effective balance to 0.0 dB
      DeviceConnectCoordinator.instance.currentDeviceNotifier.value = ConnectedDevice.localPhone();
      await EarBalanceController.instance.refreshNow();
      expect(EarBalanceController.instance.effectiveBalanceDbNotifier.value, equals(0.0));

      // Reconnecting old AirPods restores +8.0 dB
      DeviceConnectCoordinator.instance.currentDeviceNotifier.value = airpodsOld;
      await EarBalanceController.instance.refreshNow();
      expect(EarBalanceController.instance.effectiveBalanceDbNotifier.value, equals(8.0));
    });

    test('generic Bluetooth name prompts instead of auto-applying and does not carry over', () async {
      const airpods = ConnectedDevice(
        id: '11:22:33',
        name: 'AirPods Pro',
        type: DeviceType.speaker,
        protocol: ConnectionProtocol.local,
        status: 'Connected • Bluetooth Active',
      );
      const genericBt = ConnectedDevice(
        id: '99:88:77',
        name: 'Car Headset',
        type: DeviceType.speaker,
        protocol: ConnectionProtocol.local,
        status: 'Connected • Bluetooth Active',
      );

      final airKey = EarBalanceRouteResolver.resolve(airpods).deviceKey;
      await SettingsManager.setHeadphoneBalanceDb(airKey, 10.0);

      DeviceConnectCoordinator.instance.currentDeviceNotifier.value = airpods;
      await EarBalanceController.instance.refreshNow();
      expect(EarBalanceController.instance.effectiveBalanceDbNotifier.value, equals(10.0));

      // Switching to generic BT device resets effective balance to 0.0 dB
      DeviceConnectCoordinator.instance.currentDeviceNotifier.value = genericBt;
      await EarBalanceController.instance.refreshNow();
      expect(EarBalanceController.instance.activeRouteNotifier.value.isUnknownBluetooth, isTrue);
      expect(EarBalanceController.instance.effectiveBalanceDbNotifier.value, equals(0.0));

      // User confirms generic BT is a headphone and sets -6.0 dB
      final genKey = EarBalanceController.instance.activeRouteNotifier.value.deviceKey;
      await SettingsManager.setBluetoothHeadphoneChoice(genKey, true);
      await SettingsManager.setHeadphoneBalanceDb(genKey, -6.0);
      await EarBalanceController.instance.refreshNow();
      expect(EarBalanceController.instance.effectiveBalanceDbNotifier.value, equals(-6.0));
    });

    test('legacy stereoBalance migrates to pendingLegacyBalanceDb without silent assignment', () async {
      await Hive.close();
      final box = await Hive.openBox(SettingsManager.boxName);
      await box.put('stereo_balance', 0.2); // 0.2 * 60 = +12.0 dB
      await box.delete('ear_balance_legacy_migrated');
      await box.delete('ear_balance_pending_legacy_db');
      await SettingsManager.init();

      expect(SettingsManager.pendingLegacyBalanceDb, equals(12.0));
      expect(SettingsManager.headphoneBalanceDbByDevice, isEmpty);

      await SettingsManager.resolvePendingLegacyBalance(assignToDeviceKey: 'bt:airpods_pro:123456');
      expect(SettingsManager.pendingLegacyBalanceDb, isNull);
      expect(SettingsManager.headphoneBalanceDbByDevice['bt:airpods_pro:123456'], equals(12.0));
    });

    test('computeDisplayPerEarDb applies symmetric make-up after attenuation', () {
      final (l, r) = EarBalanceController.computeDisplayPerEarDb(12.0, 3.0);
      expect(l, equals(-9.0));
      expect(r, equals(3.0));
    });

    testWidgets('StereoBalanceCard renders without overflow at 360x640 @ 1.5x text scale', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: StereoBalanceCard(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(StereoBalanceCard), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
