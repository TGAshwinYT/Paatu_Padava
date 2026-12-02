import 'dart:ffi';
import 'dart:io';

import 'api.dart';

/// Generated-compatible `flutter_rust_bridge` v2 entry point for `rust_core`.
///
/// Attempting [RustLib.init] probes for the native `rust_core` shared library
/// on the current platform and throws [StateError] if it is unavailable (e.g.,
/// in Dart VM unit tests or before native compilation), allowing callers to
/// fall back to the pure-Dart engine.
class RustLib {
  RustLib._();

  static final RustLib instance = RustLib._();
  static bool _initialized = false;
  static DynamicLibrary? _dylib;

  RustLibApi get api {
    if (!_initialized || _dylib == null) {
      throw StateError('RustLib is not initialized or native library is unavailable.');
    }
    return _RustLibApiImpl();
  }

  static Future<void> init({DynamicLibrary? externalLibrary}) async {
    if (_initialized && _dylib != null) return;
    _dylib = externalLibrary ?? _openDefaultLibrary();
    _initialized = true;
  }

  static void dispose() {
    _dylib = null;
    _initialized = false;
  }

  static DynamicLibrary _openDefaultLibrary() {
    if (Platform.isAndroid || Platform.isLinux) {
      return DynamicLibrary.open('librust_core.so');
    }
    if (Platform.isIOS || Platform.isMacOS) {
      return DynamicLibrary.process();
    }
    if (Platform.isWindows) {
      return DynamicLibrary.open('rust_core.dll');
    }
    throw UnsupportedError('Unsupported platform for rust_core: ${Platform.operatingSystem}');
  }
}

abstract class RustLibApi {
  int crateApiBuildCatalogIndex({required List<CatalogEntryInput> entries});
  List<FuzzySearchHit> crateApiFuzzySearch({
    required String query,
    required int limit,
  });
  void crateApiDspSetEqGains({required List<double> gainsDb});
  void crateApiDspSetKaraokeStrength({required double strength});
  void crateApiDspSetPreampDb({required double preampDb});
  List<double> crateApiDspProcessInterleavedF32({
    required List<double> samples,
    required int sampleRate,
  });
}

class _RustLibApiImpl implements RustLibApi {
  @override
  int crateApiBuildCatalogIndex({required List<CatalogEntryInput> entries}) {
    throw UnimplementedError(
      'Run flutter_rust_bridge_codegen generate to bind crateApiBuildCatalogIndex.',
    );
  }

  @override
  List<FuzzySearchHit> crateApiFuzzySearch({
    required String query,
    required int limit,
  }) {
    throw UnimplementedError(
      'Run flutter_rust_bridge_codegen generate to bind crateApiFuzzySearch.',
    );
  }

  @override
  void crateApiDspSetEqGains({required List<double> gainsDb}) {
    throw UnimplementedError(
      'Run flutter_rust_bridge_codegen generate to bind crateApiDspSetEqGains.',
    );
  }

  @override
  void crateApiDspSetKaraokeStrength({required double strength}) {
    throw UnimplementedError(
      'Run flutter_rust_bridge_codegen generate to bind crateApiDspSetKaraokeStrength.',
    );
  }

  @override
  void crateApiDspSetPreampDb({required double preampDb}) {
    throw UnimplementedError(
      'Run flutter_rust_bridge_codegen generate to bind crateApiDspSetPreampDb.',
    );
  }

  @override
  List<double> crateApiDspProcessInterleavedF32({
    required List<double> samples,
    required int sampleRate,
  }) {
    throw UnimplementedError(
      'Run flutter_rust_bridge_codegen generate to bind crateApiDspProcessInterleavedF32.',
    );
  }
}
