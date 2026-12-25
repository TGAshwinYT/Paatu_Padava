import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/platform/app_update_service.dart';

void main() {
  group('AppUpdateService version comparison', () {
    test('parseVersion parses semver, build suffix, and build tags', () {
      expect(AppUpdateService.parseVersion('v3.1.0'), [3, 1, 0, 0]);
      expect(AppUpdateService.parseVersion('3.0.0+8'), [3, 0, 0, 8]);
      expect(AppUpdateService.parseVersion('build-42'), [0, 0, 0, 42]);
      expect(AppUpdateService.parseVersion('invalid'), [0, 0, 0, 0]);
    });

    test('isNewerVersion compares semver and build numbers accurately', () {
      expect(AppUpdateService.isNewerVersion('3.1.0', '3.0.0'), isTrue);
      expect(AppUpdateService.isNewerVersion('3.0.1', '3.0.0'), isTrue);
      expect(
        AppUpdateService.isNewerVersion('3.0.0', '3.0.0', candidateBuild: 9, currentBuild: 8),
        isTrue,
      );
      expect(
        AppUpdateService.isNewerVersion('3.0.0', '3.0.0', candidateBuild: 8, currentBuild: 8),
        isFalse,
      );
      expect(AppUpdateService.isNewerVersion('2.9.9', '3.0.0'), isFalse);
    });
  });
}
