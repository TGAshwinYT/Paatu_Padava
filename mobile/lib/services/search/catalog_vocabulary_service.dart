import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import '../../core/dsa/prefix_trie.dart';
import '../../core/dsa/symspell.dart';
import '../network/api_client.dart';
import '../platform/app_logger.dart';
import '../storage/catalog_database.dart';
import '../network/connectivity_service.dart';
import '../storage/download_manager.dart';
import '../storage/history_manager.dart';
import 'fuzzy_engine_interface.dart';
import 'fuzzy_engine_router.dart';
import 'search_models.dart';

/// Syncs a large (up to 50k+) typed vocabulary of songs, artists, albums, and movies
/// from `/api/search/vocabulary`, caches it in Hive with ETag revalidation, and powers instant 0ms entity typeahead.
class CatalogVocabularyService {
  CatalogVocabularyService._();

  static const String boxName = 'search_vocab_box';
  static const int maxEntries = 50000;
  static const int maxWordTokens = 15000;
  static final List<TypeaheadSuggestion> _entities = <TypeaheadSuggestion>[];
  static final List<(TypeaheadSuggestion, String)> _lowercasedEntities = <(TypeaheadSuggestion, String)>[];
  static PrefixTrie<TypeaheadSuggestion> _entityTrie = PrefixTrie<TypeaheadSuggestion>();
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
              weight: (r['weight'] as num?)?.toDouble() ?? 1.0,
            ));
          }
        }
      }
    } catch (e) {
      // ignore: avoid_print
      print('[CatalogVocabularyService] catalog seed load failed: $e');
    }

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
          weight: 1.25,
        ));
      }
      for (final h in historySongs) {
        addItem(TypeaheadSuggestion(
          id: h.id,
          title: h.title,
          subtitle: h.artist,
          type: TypeaheadEntityType.song,
          coverUrl: h.coverUrl,
          weight: 1.1,
        ));
      }
      for (final d in downloadSongs) {
        addItem(TypeaheadSuggestion(
          id: d.id,
          title: d.title,
          subtitle: d.artist,
          type: TypeaheadEntityType.song,
          coverUrl: d.coverUrl,
          weight: 1.1,
        ));
      }
    } catch (e) {
      // ignore: avoid_print
      print('[CatalogVocabularyService] history/downloads load failed: $e');
    }

    _entities
      ..clear()
      ..addAll(loaded.take(maxEntries));

    _rebuildIndexes();
  }

  static void _rebuildIndexes() {
    _knownWords.clear();
    _wordCasing.clear();
    _lowercasedEntities.clear();
    final nextSymSpell = SymSpell(maxEditDistance: 2);
    final nextTrie = PrefixTrie<TypeaheadSuggestion>();

    for (final entity in _entities) {
      final lowerTitle = entity.title.toLowerCase();
      _lowercasedEntities.add((entity, lowerTitle));
      nextTrie.insert(entity.title, payload: entity, weight: (entity.weight * 100).round());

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
    }
    _wordSymSpell = nextSymSpell;
    _entityTrie = nextTrie;

    if (_entities.isNotEmpty) {
      FuzzyEngineRouter.rebuildEntries(
        _entities.map((e) => FuzzyCatalogEntry(id: e.title, text: e.title, weight: e.weight)),
      );
    }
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
      final box = Hive.isBoxOpen(boxName) ? Hive.box(boxName) : await Hive.openBox(boxName);
      final cachedEtag = box.get('etag')?.toString();
      final headers = <String, String>{
        if (cachedEtag != null && cachedEtag.isNotEmpty) 'If-None-Match': cachedEtag,
      };
      final res = await http
          .get(Uri.parse('$baseUrl/api/search/vocabulary?limit=$maxEntries'), headers: headers)
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 304) return;
      if (res.statusCode != 200) {
        AppLogger.log('CatalogVocabularyService', 'Vocabulary sync failed with HTTP ${res.statusCode}');
        return;
      }
      final decoded = json.decode(res.body);
      if (decoded is! Map || decoded['entries'] is! List) return;

      final list = (decoded['entries'] as List).take(maxEntries).toList();
      await box.put('entries', list);
      final nextEtag = res.headers['etag'];
      if (nextEtag != null && nextEtag.isNotEmpty) {
        await box.put('etag', nextEtag);
      }
      if (decoded['version'] != null) {
        await box.put('version', decoded['version'].toString());
      }
      await _loadFromHiveAndLocal();
    } catch (e) {
      AppLogger.log('CatalogVocabularyService', 'Vocabulary sync error: $e');
    }
  }

  /// Instant O(K + M) offline entity suggestions matching [query].
  static List<TypeaheadSuggestion> queryEntities(String query, {int limit = 8}) {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty || _entities.isEmpty) return const [];

    final results = <TypeaheadSuggestion>[];
    final seenKeys = <String>{};

    for (final m in _entityTrie.findByPrefix(clean, limit: limit)) {
      final e = m.payload;
      if (e != null && seenKeys.add('${e.type.name}:${e.title}')) {
        results.add(e);
      }
    }

    if (results.length < limit) {
      for (final (entity, lowerTitle) in _lowercasedEntities) {
        if (results.length >= limit) break;
        if (lowerTitle.contains(clean) && seenKeys.add('${entity.type.name}:${entity.title}')) {
          results.add(entity);
        }
      }
    }

    return results.take(limit).toList(growable: false);
  }

  @visibleForTesting
  static void seedForTest(List<TypeaheadSuggestion> items) {
    _entities
      ..clear()
      ..addAll(items);
    _rebuildIndexes();
  }
}
