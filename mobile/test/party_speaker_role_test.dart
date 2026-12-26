import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/party/party_speaker_role.dart';
import 'package:paatu_padava_mobile/ui/widgets/party/party_surround_sheet.dart';
import 'helpers/layout_harness.dart';

void main() {
  group('PartySpeakerRoles', () {
    test('autoAssign handles 1 to 6 phones per Room Surround plan', () {
      expect(PartySpeakerRoles.autoAssign(['a']), {'a': SpeakerRole.all});
      expect(PartySpeakerRoles.autoAssign(['a', 'b']), {
        'a': SpeakerRole.frontLeft,
        'b': SpeakerRole.frontRight,
      });
      expect(PartySpeakerRoles.autoAssign(['a', 'b', 'c']), {
        'a': SpeakerRole.frontLeft,
        'b': SpeakerRole.frontRight,
        'c': SpeakerRole.rearLeft,
      });
      expect(PartySpeakerRoles.autoAssign(['a', 'b', 'c', 'd']), {
        'a': SpeakerRole.frontLeft,
        'b': SpeakerRole.frontRight,
        'c': SpeakerRole.rearLeft,
        'd': SpeakerRole.rearRight,
      });
      expect(PartySpeakerRoles.autoAssign(['a', 'b', 'c', 'd', 'e', 'f']), {
        'a': SpeakerRole.frontLeft,
        'b': SpeakerRole.frontRight,
        'c': SpeakerRole.center,
        'd': SpeakerRole.rearLeft,
        'e': SpeakerRole.rearRight,
        'f': SpeakerRole.all,
      });
    });

    test('payload round-trip safely falls back unknown roles to all', () {
      final payload = PartySpeakerRoles.toPayload({
        'p1': SpeakerRole.frontLeft,
        'p2': SpeakerRole.rearRight,
      });
      expect(payload['mode'], 'surround');
      final decoded = PartySpeakerRoles.fromPayload({
        'roles': {'p1': 'frontLeft', 'p2': 'futureUnknownRole'},
      });
      expect(decoded['p1'], SpeakerRole.frontLeft);
      expect(decoded['p2'], SpeakerRole.all);
    });

    test('rear roles include L-R diff mix, fallback floor, and 14ms delay', () {
      final rearL = PartySpeakerRoles.specFor(SpeakerRole.rearLeft);
      final rearR = PartySpeakerRoles.specFor(SpeakerRole.rearRight);
      expect(rearL.diffMix, greaterThan(0));
      expect(rearL.fallbackFloor, greaterThan(0));
      expect(rearL.extraRearDelayMs, equals(14));
      expect(rearR.extraRearDelayMs, equals(14));
    });
  });

  group('PartySurroundSheet layout', () {
    for (final device in kDevices) {
      for (final scale in kTextScales) {
        testWidgets(
          '${device.name} @ text x$scale has no layout errors',
          (tester) async {
            final report = await pumpAndCollectLayoutErrors(
              tester,
              const Scaffold(body: PartySurroundSheet()),
              device: device,
              textScale: scale,
            );
            expect(report.layoutErrors, isEmpty);
            expect(report.otherErrors, isEmpty);
          },
        );
      }
    }
  });
}
