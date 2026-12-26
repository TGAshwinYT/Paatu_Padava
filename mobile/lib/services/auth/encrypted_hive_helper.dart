import 'dart:convert';
import 'dart:typed_data';
import 'package:hive/hive.dart';
import '../platform/app_logger.dart';
import 'secure_storage_service.dart';

/// Opens Hive boxes encrypted with a 256-bit AES key persisted in hardware-backed
/// [SecureStorageService] (Android Keystore / iOS Keychain), migrating legacy
/// unencrypted boxes atomically without data loss.
class EncryptedHiveHelper {
  static const String _keyStorageName = 'hive_aes_key_v1';
  static const String _migratedPrefix = 'hive_enc_migrated_v1_';
  static Uint8List? _cachedKey;
  static Future<Uint8List>? _keyFuture;
  static final Map<String, Future<dynamic>> _openingBoxes = {};

  static Future<Uint8List> _getOrCreateKey() {
    if (_cachedKey != null) return Future.value(_cachedKey!);
    final existingFuture = _keyFuture;
    if (existingFuture != null) return existingFuture;

    final future = () async {
      final existing = await SecureStorageService.read(_keyStorageName);
      if (existing != null && existing.isNotEmpty) {
        final decoded = base64Url.decode(existing);
        if (decoded.length != 32) {
          throw StateError('Stored Hive encryption key has invalid length (${decoded.length}).');
        }
        _cachedKey = Uint8List.fromList(decoded);
        return _cachedKey!;
      }

      final authMigrated = await SecureStorageService.read('${_migratedPrefix}auth_box') == '1';
      final favMigrated = await SecureStorageService.read('${_migratedPrefix}favorite_songs') == '1';
      if ((authMigrated && await Hive.boxExists('auth_box')) ||
          (favMigrated && await Hive.boxExists('favorite_songs'))) {
        throw StateError('Hive encryption key missing while encrypted boxes already exist on disk.');
      }

      final generated = Uint8List.fromList(Hive.generateSecureKey());
      final encoded = base64UrlEncode(generated);
      await SecureStorageService.write(_keyStorageName, encoded);
      final verified = await SecureStorageService.read(_keyStorageName);
      if (verified != encoded) {
        throw StateError('Failed to durably persist Hive encryption key.');
      }
      _cachedKey = generated;
      return generated;
    }().whenComplete(() {
      _keyFuture = null;
    });

    _keyFuture = future;
    return future;
  }

  /// Opens [boxName] with AES-256 encryption, safely migrating any legacy
  /// unencrypted data on disk without losing existing entries.
  static Future<Box<T>> openEncryptedBox<T>(String boxName) {
    final inflight = _openingBoxes[boxName];
    if (inflight != null) {
      return inflight.then((box) => box as Box<T>);
    }

    final future = _openEncryptedBoxImpl<T>(boxName).whenComplete(() {
      _openingBoxes.remove(boxName);
    });
    _openingBoxes[boxName] = future;
    return future;
  }

  static Future<Box<T>> _openEncryptedBoxImpl<T>(String boxName) async {
    final key = await _getOrCreateKey();
    final cipher = HiveAesCipher(key);
    final markerKey = '$_migratedPrefix$boxName';
    final alreadyMigrated = await SecureStorageService.read(markerKey) == '1';

    if (Hive.isBoxOpen(boxName)) {
      if (alreadyMigrated) {
        return Hive.box<T>(boxName);
      }
      // Close any plaintext box opened earlier before migrating to ciphertext.
      await Hive.box<T>(boxName).close();
    }

    final tmpName = '${boxName}_enc_tmp';

    if (!alreadyMigrated && await Hive.boxExists(tmpName)) {
      // Recover from an interrupted migration using the verified encrypted staging box.
      final Map<dynamic, T> stagedData = {};
      final tmpBox = await Hive.openBox<T>(tmpName, encryptionCipher: cipher, crashRecovery: false);
      try {
        for (final k in tmpBox.keys) {
          final v = tmpBox.get(k);
          if (v != null) stagedData[k] = v;
        }
      } finally {
        await tmpBox.close();
      }
      if (await Hive.boxExists(boxName)) {
        await Hive.deleteBoxFromDisk(boxName);
      }
      final encryptedBox = await Hive.openBox<T>(boxName, encryptionCipher: cipher);
      if (stagedData.isNotEmpty) {
        await encryptedBox.putAll(stagedData);
        await encryptedBox.flush();
      }
      await SecureStorageService.write(markerKey, '1');
      await Hive.deleteBoxFromDisk(tmpName);
      return encryptedBox;
    }

    if (!alreadyMigrated && await Hive.boxExists(boxName)) {
      // 1. Read legacy plaintext entries; abort immediately if reading fails.
      final Map<dynamic, T> legacyData = {};
      final legacyBox = await Hive.openBox<T>(boxName, crashRecovery: false);
      try {
        for (final k in legacyBox.keys) {
          final v = legacyBox.get(k);
          if (v != null) legacyData[k] = v;
        }
      } finally {
        await legacyBox.close();
      }

      // 2. Stage & verify encrypted copy in a temporary box before replacing legacy disk file.
      final tmpBox = await Hive.openBox<T>(tmpName, encryptionCipher: cipher);
      if (legacyData.isNotEmpty) {
        await tmpBox.putAll(legacyData);
        await tmpBox.flush();
      }
      if (tmpBox.length != legacyData.length) {
        await tmpBox.close();
        throw StateError('Encrypted staging verification failed for "$boxName".');
      }
      await tmpBox.close();

      // 3. Replace legacy file with encrypted box and verify before deleting staging backup.
      await Hive.deleteBoxFromDisk(boxName);
      final encryptedBox = await Hive.openBox<T>(boxName, encryptionCipher: cipher);
      if (legacyData.isNotEmpty) {
        await encryptedBox.putAll(legacyData);
        await encryptedBox.flush();
      }
      await SecureStorageService.write(markerKey, '1');
      try {
        await Hive.deleteBoxFromDisk(tmpName);
      } catch (e) {
        AppLogger.debug('EncryptedHiveHelper', 'Staging cleanup notice: $e');
      }
      return encryptedBox;
    }

    final box = await Hive.openBox<T>(boxName, encryptionCipher: cipher);
    if (!alreadyMigrated) {
      await SecureStorageService.write(markerKey, '1');
    }
    return box;
  }
}
