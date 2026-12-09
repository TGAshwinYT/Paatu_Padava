import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';

import '../../src/rust/api.dart';
import '../../src/rust/frb_generated.dart';
import '../platform/app_logger.dart';
import 'fuzzy_engine_interface.dart';

/// Native Rust implementation of [FuzzyEngine] via `flutter_rust_bridge` v2.
class RustFuzzyEngine implements FuzzyEngine {
  bool _available = false;
  bool _initAttempted = false;

  @override
  String get name => 'rust';

  @override
  bool get isAvailable => _available;

  @override
  Future<bool> init() async {
    if (_initAttempted) return _available;
    _initAttempted = true;
    try {
      final externalLib = Platform.isIOS
          ? ExternalLibrary.process(iKnowHowToUseIt: true)
          : null;
      await RustLib.init(externalLibrary: externalLib);
      _available = true;
    } catch (e) {
      _available = false;
      AppLogger.log(
        'FuzzySearchService',
        'Rust native fuzzy engine unavailable ($e); falling back to DartFuzzyEngine.',
      );
    }
    return _available;
  }

  @override
  Future<int> buildIndex(List<FuzzyCatalogEntry> entries) async {
    if (!_available) {
      throw StateError('RustFuzzyEngine is not available.');
    }
    final inputs = entries
        .map((e) => CatalogEntryInput(id: e.id, text: e.text, weight: e.weight))
        .toList(growable: false);
    return buildCatalogIndex(entries: inputs);
  }

  @override
  List<FuzzyEngineHit> search(String query, {int limit = 10}) {
    if (!_available) {
      throw StateError('RustFuzzyEngine is not available.');
    }
    final hits = fuzzySearch(query: query, limit: limit);
    return hits
        .map((h) => FuzzyEngineHit(id: h.id, score: h.score))
        .toList(growable: false);
  }

  Future<List<FuzzyEngineHit>> searchAsync(String query, {int limit = 10}) async {
    if (!_available) {
      throw StateError('RustFuzzyEngine is not available.');
    }
    final hits = await fuzzySearchAsync(query: query, limit: limit);
    return hits
        .map((h) => FuzzyEngineHit(id: h.id, score: h.score))
        .toList(growable: false);
  }
}
