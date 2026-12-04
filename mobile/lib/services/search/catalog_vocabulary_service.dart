import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import '../../core/dsa/symspell.dart';
import '../api_client.dart';
import '../catalog_database.dart';
import '../connectivity_service.dart';
import '../download_manager.dart';
import '../history_manager.dart';
import 'fuzzy_engine_interface.dart';
import 'fuzzy_engine_router.dart';
import 'search_models.dart';

/// Syncs a large (up to 50k+) typed vocabulary of songs, artists, albums, and movies
/// from `/api/search/vocabulary`, caches it in Hive, and powers instant 0ms entity typeahead.
class CatalogVocabularyService {
  CatalogVocabularyService._();

  static const String boxName = 'search_vocab_box';
  static const int maxEntries = 50000;
  static const int maxWordTokens = 15000;
  static final List<TypeaheadSuggestion> _entities = <TypeaheadSuggestion>[];
  static final Set<String> _knownWords = <String>{};
  static final Map<String, String> _wordCasing = <String, String>{};
  static SymSpell _wordSymSpell = SymSpell(maxEditDistance: 2);
  static final RegExp _tokenSplitRegex = RegExp(r"[\s,._\-!?/\\&|:;()\[\]{}\x22']+");
  static bool _initialized = false;

  static List<TypeaheadSuggestion> get entities => List.unmodifiable(_entities);

  static Future<void> init({bool refreshFromBackend = true}) async {
    if (_initialized) return;
    _initialized = true;
    await _loadFromHiveAndLocal();
    if (refreshFromBackend && ConnectivityService.currentIsOnline) {
      unawaited(syncFromBackend());
    }
  }

  static Future<void> _loadFromHiveAndLocal() async {
    final loaded = <TypeaheadSuggestion>[];
    final seen = <String>{};

    void addItem(TypeaheadSuggestion item) {
      final key = '${item.type.name}:${item.title.toLowerCase().trim()}';
      if (item.title.trim().isEmpty || !seen.add(key)) return;
      loaded.add(item);
    }

    try {
      final box = await Hive.openBox(boxName);
      final raw = box.get('entries');
      if (raw is List) {
        for (final r in raw) {
          if (r is Map) {
            final typeStr = r['type']?.toString() ?? 'song';
            final entityType = TypeaheadEntityType.values.firstWhere(
              (e) => e.name == typeStr,
              orElse: () => TypeaheadEntityType.song,
            );
            addItem(TypeaheadSuggestion(
              id: r['id']?.toString() ?? '',
              title: r['text']?.toString() ?? '',
              subtitle: r['subtitle']?.toString(),
              type: entityType,
            ));
          }
        }
      }
    } catch (_) {}

    try {
      final historySongs = HistoryManager.getHistory();
      final downloadSongs = DownloadManager.getDownloadedSongs();
      for (final a in CatalogDatabase.extractArtistsFromSongs([...historySongs, ...downloadSongs], limit: 200)) {
        final name = a['name']?.toString() ?? '';
        if (name.isEmpty) continue;
        addItem(TypeaheadSuggestion(
          id: a['id']?.toString() ?? name,
          title: name,
          subtitle: 'Artist',
          type: TypeaheadEntityType.artist,
          coverUrl: a['image']?.toString(),
        ));
      }
      for (final h in historySongs) {
        addItem(TypeaheadSuggestion(
          id: h.id,
          title: h.title,
          subtitle: h.artist,
          type: TypeaheadEntityType.song,
          coverUrl: h.coverUrl,
        ));
      }
      for (final d in downloadSongs) {
        addItem(TypeaheadSuggestion(
          id: d.id,
          title: d.title,
          subtitle: d.artist,
          type: TypeaheadEntityType.song,
          coverUrl: d.coverUrl,
        ));
      }
    } catch (_) {}

    _entities
      ..clear()
      ..addAll(loaded.take(maxEntries));

    _rebuildWordIndex();

    if (_entities.isNotEmpty) {
      FuzzyEngineRouter.rebuildEntries(
        _entities.map((e) => FuzzyCatalogEntry(id: e.title, text: e.title, weight: 1.0)),
      );
    }
  }

  static void _rebuildWordIndex() {
    _knownWords.clear();
    _wordCasing.clear();
    final nextSymSpell = SymSpell(maxEditDistance: 2);
    for (final entity in _entities) {
      final rawTokens = entity.title.split(_tokenSplitRegex);
      for (final tok in rawTokens) {
        final clean = tok.trim();
        if (clean.length < 3) continue;
        final lower = clean.toLowerCase();
        if (_knownWords.length >= maxWordTokens && !_knownWords.contains(lower)) continue;
        if (_knownWords.add(lower)) {
          _wordCasing[lower] = clean;
          nextSymSpell.insert(lower);
        }
      }
      if (_knownWords.length >= maxWordTokens) break;
    }
    _wordSymSpell = nextSymSpell;
  }

  /// Returns true when [token] appears in the synced catalog vocabulary.
  static bool isKnownWord(String token) => _knownWords.contains(token.toLowerCase().trim());

  /// Returns the closest catalog word correction for a single misspelled [token], or null.
  static String? bestWordCorrection(String token) {
    final lower = token.toLowerCase().trim();
    if (lower.length < 4 || _knownWords.contains(lower)) return null;
    final maxDist = lower.length >= 6 ? 2 : 1;
    final hits = _wordSymSpell.lookup(lower, maxDistance: maxDist, limit: 3);
    if (hits.isEmpty) return null;
    final best = hits.first;
    if (best.distance <= 0 || best.term == lower) return null;
    return _wordCasing[best.term] ?? best.term;
  }

  static Future<void> syncFromBackend() async {
    try {
      final baseUrl = ApiClient.baseUrl;
      final res = await http
          .get(Uri.parse('$baseUrl/api/search/vocabulary?limit=$maxEntries'))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return;
      final decoded = json.decode(res.body);
      if (decoded is! Map || decoded['entries'] is! List) return;

      final list = (decoded['entries'] as List).take(maxEntries).toList();
      final box = Hive.isBoxOpen(boxName) ? Hive.box(boxName) : await Hive.openBox(boxName);
      await box.put('entries', list);
      await _loadFromHiveAndLocal();
    } catch (e) {
      debugPrint('[CatalogVocabularyService] sync notice: $e');
    }
  }

  /// Instant 0ms offline entity suggestions matching [query].
  static List<TypeaheadSuggestion> queryEntities(String query, {int limit = 8}) {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty || _entities.isEmpty) return const [];
    final prefixMatches = <TypeaheadSuggestion>[];
    final containsMatches = <TypeaheadSuggestion>[];

    for (final e in _entities) {
      final lower = e.title.toLowerCase();
      if (lower.startsWith(clean)) {
        prefixMatches.add(e);
      } else if (lower.contains(clean)) {
        containsMatches.add(e);
      }
      if (prefixMatches.length >= limit) break;
    }

    return [...prefixMatches, ...containsMatches].take(limit).toList(growable: false);
  }

  @visibleForTesting
  static void seedForTest(List<TypeaheadSuggestion> items) {
    _entities
      ..clear()
      ..addAll(items);
    _rebuildWordIndex();
    if (_entities.isNotEmpty) {
      FuzzyEngineRouter.rebuildEntries(
        _entities.map((e) => FuzzyCatalogEntry(id: e.title, text: e.title, weight: 1.0)),
      );
    }
  }
}
