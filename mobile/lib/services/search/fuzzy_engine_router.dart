import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../src/rust/api.dart' as rust_api;
import '../platform/app_logger.dart';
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
  static bool _rustIndexReady = false;
  static bool _warningLogged = false;
  static List<FuzzyCatalogEntry> _lastEntries = const [];
  static Future<void>? _pendingRustSync;
  static int _rebuildEpoch = 0;

  static bool get _canUseRust =>
      useRustEngine && !_rustDisabledByError && _rustEngine.isAvailable;

  static bool get isRustSearchReady => _canUseRust && _rustIndexReady;

  static int get indexedCount => _lastEntries.length;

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
      _rustIndexReady = false;
      _logOnce('Native rust_core unavailable; using DartFuzzyEngine fallback.');
    } else if (_lastEntries.isNotEmpty) {
      final epoch = ++_rebuildEpoch;
      final syncFuture = _syncRustIndex(_lastEntries, epoch, previous: _pendingRustSync);
      _pendingRustSync = syncFuture;
      await syncFuture;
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
    _rustIndexReady = false;
    _logOnce('Rust $context failed ($error); disabled Rust for session.');
  }

  static Future<void> _syncRustIndex(
    List<FuzzyCatalogEntry> entries,
    int epoch, {
    Future<void>? previous,
  }) async {
    if (previous != null) {
      try {
        await previous;
      } catch (e) {
        _logOnce('Previous Rust index build failed ($e)');
      }
    }
    if (!_canUseRust || epoch != _rebuildEpoch) return;
    try {
      await _rustEngine.buildIndex(entries);
      if (epoch == _rebuildEpoch) {
        _rustIndexReady = true;
      }
    } catch (e) {
      _disableRust('buildIndex', e);
    }
  }

  static void rebuildEntries(Iterable<FuzzyCatalogEntry> entries) {
    ensureInitializedSync();
    final list = entries.where((e) => e.text.trim().isNotEmpty).toList();
    _lastEntries = list;
    final epoch = ++_rebuildEpoch;

    unawaited(_dartEngine.buildIndex(list));
    if (_canUseRust) {
      _pendingRustSync = _syncRustIndex(list, epoch, previous: _pendingRustSync);
    }
  }

  static void rebuildIndex(Iterable<String> terms) {
    final entries = <FuzzyCatalogEntry>[];
    for (final term in terms) {
      final t = term.trim();
      if (t.isEmpty) continue;
      entries.add(FuzzyCatalogEntry(id: t, text: t, weight: 1.0));
    }
    rebuildEntries(entries);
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
    if (isRustSearchReady) {
      try {
        return _rustEngine.search(query, limit: limit);
      } catch (e) {
        _disableRust('search', e);
      }
    }
    return _dartEngine.search(query, limit: limit);
  }

  static Future<List<FuzzyEngineHit>> searchAsync(String query, {int limit = 5}) async {
    ensureInitializedSync();
    if (isRustSearchReady) {
      try {
        if (_lastEntries.length > 5000) {
          return await _rustEngine.searchAsync(query, limit: limit);
        }
        return _rustEngine.search(query, limit: limit);
      } catch (e) {
        _disableRust('searchAsync', e);
      }
    }
    return Future<List<FuzzyEngineHit>>(() => _dartEngine.search(query, limit: limit));
  }

  static FuzzyEngineHit? correctQueryWords(String query) {
    ensureInitializedSync();
    if (!isRustSearchReady) return null;
    try {
      final hit = rust_api.correctQueryWords(query: query);
      if (hit == null) return null;
      return FuzzyEngineHit(id: hit.id, score: hit.score);
    } catch (e) {
      _disableRust('correctQueryWords', e);
      return null;
    }
  }
}
