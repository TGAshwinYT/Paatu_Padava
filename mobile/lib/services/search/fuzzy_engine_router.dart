import 'dart:async';

import 'package:flutter/foundation.dart';

import '../app_logger.dart';
import 'dart_fuzzy_engine.dart';
import 'fuzzy_engine_interface.dart';
import 'rust_fuzzy_engine.dart';

/// Manages engine selection, one-time native probe, and permanent fallback to Dart on failure.
class FuzzyEngineRouter {
  FuzzyEngineRouter._();

  static bool useRustEngine = true;
  static final RustFuzzyEngine _rustEngine = RustFuzzyEngine();
  static final DartFuzzyEngine _dartEngine = DartFuzzyEngine();
  static bool _initialized = false;
  static bool _rustDisabledByError = false;
  static bool _warningLogged = false;
  static List<FuzzyCatalogEntry> _lastEntries = const [];
  static Future<void>? _pendingRustSync;

  static bool get _canUseRust =>
      useRustEngine && !_rustDisabledByError && _rustEngine.isAvailable;

  static FuzzyEngine get activeEngine => _canUseRust ? _rustEngine : _dartEngine;

  static String get activeEngineName => activeEngine.name;

  static void ensureInitializedSync() {
    if (_initialized) return;
    _initialized = true;
    unawaited(init());
  }

  static Future<FuzzyEngine> init() async {
    await _dartEngine.init();
    if (!useRustEngine || _rustDisabledByError) {
      _initialized = true;
      return _dartEngine;
    }

    final ok = await _rustEngine.init();
    _initialized = true;
    if (!ok) {
      _rustDisabledByError = true;
      _logOnce('Native rust_core unavailable; using DartFuzzyEngine fallback.');
    } else if (_lastEntries.isNotEmpty) {
      await _syncRustIndex(_lastEntries);
    }
    return activeEngine;
  }

  static void _logOnce(String message) {
    if (_warningLogged) return;
    _warningLogged = true;
    AppLogger.log('FuzzySearchService', message);
  }

  static void _disableRust(String context, Object error) {
    _rustDisabledByError = true;
    _logOnce('Rust $context failed ($error); disabled Rust for session.');
  }

  static Future<void> _syncRustIndex(List<FuzzyCatalogEntry> entries) async {
    if (!_canUseRust) return;
    try {
      await _rustEngine.buildIndex(entries);
    } catch (e) {
      _disableRust('buildIndex', e);
    }
  }

  static void rebuildIndex(Iterable<String> terms) {
    ensureInitializedSync();
    final entries = <FuzzyCatalogEntry>[];
    for (final term in terms) {
      final t = term.trim();
      if (t.isEmpty) continue;
      entries.add(FuzzyCatalogEntry(id: t, text: t, weight: 1.0));
    }
    _lastEntries = entries;

    unawaited(_dartEngine.buildIndex(entries));
    if (_canUseRust) {
      _pendingRustSync = _syncRustIndex(entries);
    }
  }

  @visibleForTesting
  static Future<void> flushPendingSyncForTest() async {
    final pending = _pendingRustSync;
    if (pending != null) {
      await pending;
    }
  }

  static List<FuzzyEngineHit> search(String query, {int limit = 5}) {
    ensureInitializedSync();
    if (_canUseRust) {
      try {
        return _rustEngine.search(query, limit: limit);
      } catch (e) {
        _disableRust('search', e);
      }
    }
    return _dartEngine.search(query, limit: limit);
  }
}
