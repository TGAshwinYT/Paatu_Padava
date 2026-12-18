import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:paatu_padava_mobile/services/auth/encrypted_hive_helper.dart';
import 'package:paatu_padava_mobile/services/auth/secure_storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('paatu_enc_hive_test_');
    Hive.init(tempDir.path);
    SecureStorageService.clearFallbackForTesting();
  });

  tearDown(() async {
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('openEncryptedBox migrates legacy unencrypted box and persists encrypted data', () async {
    const boxName = 'test_auth_migration';
    final legacy = await Hive.openBox(boxName);
    await legacy.put('user_profile', {'id': 'u1', 'username': 'Ash'});
    await legacy.close();

    final encrypted = await EncryptedHiveHelper.openEncryptedBox(boxName);
    expect(encrypted.get('user_profile'), {'id': 'u1', 'username': 'Ash'});
    await encrypted.close();

    // Reopening with EncryptedHiveHelper succeeds with the stored AES key
    final reopened = await EncryptedHiveHelper.openEncryptedBox(boxName);
    addTearDown(() async {
      if (reopened.isOpen) await reopened.close();
    });
    expect(reopened.get('user_profile'), {'id': 'u1', 'username': 'Ash'});
    await reopened.close();
  });

  test('concurrent openEncryptedBox calls share a single AES key', () async {
    final boxes = await Future.wait([
      EncryptedHiveHelper.openEncryptedBox('concurrent_a'),
      EncryptedHiveHelper.openEncryptedBox('concurrent_b'),
    ]);
    await boxes[0].put('k', 'v1');
    await boxes[1].put('k', 'v2');
    await Hive.close();

    final reopenedA = await EncryptedHiveHelper.openEncryptedBox('concurrent_a');
    final reopenedB = await EncryptedHiveHelper.openEncryptedBox('concurrent_b');
    addTearDown(() async {
      if (reopenedA.isOpen) await reopenedA.close();
      if (reopenedB.isOpen) await reopenedB.close();
    });
    expect(reopenedA.get('k'), 'v1');
    expect(reopenedB.get('k'), 'v2');
    await reopenedA.close();
    await reopenedB.close();
  });
}
