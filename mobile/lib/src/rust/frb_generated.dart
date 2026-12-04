import 'dart:ffi';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';

import 'api.dart';

/// Pre-codegen placeholder for `flutter_rust_bridge` v2.13.0.
///
/// Overwritten by `flutter_rust_bridge_codegen generate` in CI / binding sync.
/// Until real generated FFI glue is present, [RustLib.init] always throws so
/// callers fail fast during initialization and fall back cleanly to Dart.
class RustLib {
  RustLib._();

  static final RustLib instance = RustLib._();

  RustLibApi get api => throw StateError(
        'FRB bindings have not been generated yet. '
        'Run `flutter_rust_bridge_codegen generate` first.',
      );

  static Future<void> init({ExternalLibrary? externalLibrary}) async {
    if (externalLibrary == null) {
      if (Platform.isAndroid || Platform.isLinux) {
        DynamicLibrary.open('librust_core.so');
      } else if (Platform.isWindows) {
        DynamicLibrary.open('rust_core.dll');
      } else if (!Platform.isIOS && !Platform.isMacOS) {
        throw UnsupportedError('Unsupported platform: ${Platform.operatingSystem}');
      }
    }
    throw UnsupportedError(
      'FRB generated bindings missing. Run `flutter_rust_bridge_codegen generate`.',
    );
  }

  static void dispose() {}
}

abstract class RustLibApi {
  Future<int> crateApiBuildCatalogIndex({
    required List<CatalogEntryInput> entries,
  });
  List<FuzzySearchHit> crateApiFuzzySearch({
    required String query,
    required int limit,
  });
  Future<List<FuzzySearchHit>> crateApiFuzzySearchAsync({
    required String query,
    required int limit,
  });
}
