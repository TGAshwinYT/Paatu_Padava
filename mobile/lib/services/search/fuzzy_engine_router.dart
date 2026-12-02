import '../app_logger.dart';
import 'dart_fuzzy_engine.dart';
import 'fuzzy_engine_interface.dart';
import 'rust_fuzzy_engine.dart';

/// Manages engine selection, one-time native probe, and automatic Dart fallback.
class FuzzyEngineRouter {
  FuzzyEngineRouter._();

  static bool useRustEngine = true;
  static final RustFuzzyEngine _rustEngine = RustFuzzyEngine();
  static final DartFuzzyEngine _dartEngine = DartFuzzyEngine();
  static bool _initialized = false;
  static bool _warningLogged = false;
  static List<FuzzyCatalogEntry> _lastEntries = const [];

  static FuzzyEngine get activeEngine =>
      (useRustEngine && _rustEngine.isAvailable) ? _rustEngine : _dartEngine;

  static String get activeEngineName => activeEngine.name;

  static void ensureInitializedSync() {
    if (_initialized) return;
    _initialized = true;
    // Kick off non-blocking native probe; Dart engine is immediately ready.
    init();
  }

  static Future<FuzzyEngine> init() async {
    await _dartEngine.init();
    if (!useRustEngine) {
      _initialized = true;
      return _dartEngine;
    }

    final ok = await _rustEngine.init();
    _initialized = true;
    if (!ok && !_warningLogged) {
      _warningLogged = true;
      AppLogger.log(
        'FuzzySearchService',
        'Native rust_core unavailable; using DartFuzzyEngine fallback.',
      );
    } else if (ok && _lastEntries.isNotEmpty) {
      try {
        _rustEngine.buildIndex(_lastEntries);
      } catch (e) {
        if (!_warningLogged) {
          _warningLogged = true;
          AppLogger.log(
            'FuzzySearchService',
            'Rust index sync failed ($e); falling back to DartFuzzyEngine.',
          );
        }
      }
    }
    return activeEngine;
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

    _dartEngine.buildIndex(entries);
    if (useRustEngine && _rustEngine.isAvailable) {
      try {
        _rustEngine.buildIndex(entries);
      } catch (e) {
        if (!_warningLogged) {
          _warningLogged = true;
          AppLogger.log(
            'FuzzySearchService',
            'Rust buildIndex failed ($e); using DartFuzzyEngine.',
          );
        }
      }
    }
  }

  static List<FuzzyEngineHit> search(String query, {int limit = 5}) {
    ensureInitializedSync();
    if (useRustEngine && _rustEngine.isAvailable) {
      try {
        return _rustEngine.search(query, limit: limit);
      } catch (e) {
        if (!_warningLogged) {
          _warningLogged = true;
          AppLogger.log(
            'FuzzySearchService',
            'Rust search failed ($e); falling back to DartFuzzyEngine.',
          );
        }
      }
    }
    return _dartEngine.search(query, limit: limit);
  }
}
