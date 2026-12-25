import 'dart:async';
import '../../core/dsa/string_similarity.dart';
import '../../domain/models/song.dart';
import '../../core/dsa/bk_tree.dart';
import '../../core/dsa/lru_cache.dart';
import '../../core/dsa/symspell.dart';
import '../../core/dsa/trigram_index.dart';
import '../network/saavn_client.dart';
import 'fuzzy_dictionary.dart';
import '../../logic/lyrics/indic_romanizer.dart';
import '../platform/app_logger.dart';
import 'catalog_vocabulary_service.dart';
import 'fuzzy_engine_router.dart';

class FuzzyCorrectionResult {
  final String original;
  final String corrected;
  final int score;

  const FuzzyCorrectionResult({
    required this.original,
    required this.corrected,
    required this.score,
  });
}

class FuzzySearchService {
  static bool get useRustEngine => FuzzyEngineRouter.useRustEngine;
  static set useRustEngine(bool value) {
    FuzzyEngineRouter.useRustEngine = value;
    _correctionCache.clear();
  }

  static String get activeEngineName => FuzzyEngineRouter.activeEngineName;

  static const Set<String> _coreDictionary = kCoreFuzzyDictionary;

  static final Set<String> _candidateDictionary = Set<String>.from(_coreDictionary);
  static const int maxDynamicCandidates = 100;
  static const int maxLibraryCandidates = 100;
  static final Set<String> _libraryCandidates = <String>{};
  static final List<String> _dynamicHistory = [];
  static final LruCache<String, FuzzyCorrectionResult?> _correctionCache =
      LruCache<String, FuzzyCorrectionResult?>(capacity: 100);

  static BkTree<String> _bkTree = BkTree<String>();
  static SymSpell _symSpell = SymSpell(maxEditDistance: 2);
  static SymSpell _localWordSymSpell = SymSpell(maxEditDistance: 2);
  static final Set<String> _localKnownWords = <String>{};
  static final Map<String, String> _localWordCasing = <String, String>{};
  static TrigramIndex<String> _trigramIndex = TrigramIndex<String>();
  static final Map<String, String> _normalizedToOriginal = {};
  static final Set<String> _lowercaseCandidateSet = <String>{};
  static bool _bkTreeInitialized = false;

  static final RegExp _wordSplitRegex = RegExp(r'[\s,._\-!?/\\&|:;()\[\]{}"]+');
  static final RegExp _whitespaceSplitRegex = RegExp(r'\s+');
  static final RegExp _genericDiscoveryRegex = RegExp(
    r'^(?:top|best|latest|trending|new)?\s*(?:tamil|telugu|hindi|english|malayalam|kannada)?\s*(?:hits?|songs?|tracks?|melodies|vibes?)?$',
    caseSensitive: false,
  );

  static String _normKey(String s) => s.toLowerCase().replaceAll(_wordSplitRegex, '');

  static void _rebuildAll() {
    final nextDict = <String>{..._coreDictionary, ..._libraryCandidates, ..._dynamicHistory};
    final nextLowerSet = <String>{};
    final nextNormMap = <String, String>{};
    final nextBkTree = BkTree<String>();
    final nextSymSpell = SymSpell(maxEditDistance: 2);
    final nextWordSymSpell = SymSpell(maxEditDistance: 2);
    final nextKnownWords = <String>{};
    final nextWordCasing = <String, String>{};
    final nextTrigram = TrigramIndex<String>();

    nextBkTree.insertAll(nextDict);
    for (final term in nextDict) {
      nextLowerSet.add(term.toLowerCase().trim());
      nextNormMap[_normKey(term)] = term;
      nextSymSpell.insert(term);
      nextTrigram.insert(term, payload: term);
      for (final tok in term.split(_wordSplitRegex)) {
        final cleanTok = tok.trim();
        if (cleanTok.length < 3) continue;
        final lowerTok = cleanTok.toLowerCase();
        if (nextKnownWords.add(lowerTok)) {
          nextWordCasing[lowerTok] = cleanTok;
          nextWordSymSpell.insert(lowerTok);
        }
      }
    }

    _candidateDictionary..clear()..addAll(nextDict);
    _lowercaseCandidateSet..clear()..addAll(nextLowerSet);
    _normalizedToOriginal..clear()..addAll(nextNormMap);
    _bkTree = nextBkTree;
    _symSpell = nextSymSpell;
    _localWordSymSpell = nextWordSymSpell;
    _localKnownWords..clear()..addAll(nextKnownWords);
    _localWordCasing..clear()..addAll(nextWordCasing);
    _trigramIndex = nextTrigram;
    _correctionCache.clear();
    if (CatalogVocabularyService.entities.length <= nextDict.length) {
      FuzzyEngineRouter.rebuildIndex(nextDict);
    }
  }

  static void _ensureInitialized() {
    if (!_bkTreeInitialized) {
      _rebuildAll();
      _bkTreeInitialized = true;
    }
  }

  /// Asynchronously builds dictionaries without UI hitch
  static Future<void> ensureInitializedAsync() async {
    await FuzzyEngineRouter.init();
    if (_bkTreeInitialized) return;
    await Future.microtask(() => _ensureInitialized());
  }

  /// High-performance O(1) membership check against the candidate dictionary
  static bool containsCandidate(String term) {
    _ensureInitialized();
    return _lowercaseCandidateSet.contains(term.toLowerCase().trim());
  }

  /// Direct accessor for candidate dictionary terms
  static Set<String> get candidateDictionary {
    _ensureInitialized();
    return _candidateDictionary;
  }

  /// Evaluates whether [song] matches [query] across title, artist, and album.
  /// Includes full-phrase substring matching and 1-character typo tolerance (Levenshtein distance <= 1).
  static bool matchesSong(Song song, String query) {
    final lower = query.trim().toLowerCase();
    if (lower.isEmpty) return false;
    final tLower = song.title.toLowerCase();
    final aLower = song.artist.toLowerCase();
    final albLower = song.album.toLowerCase();

    bool matchesWordStart(String text, String prefix) {
      if (text.startsWith(prefix)) return true;
      for (final t in text.split(_wordSplitRegex)) {
        if (t.startsWith(prefix)) return true;
      }
      return false;
    }

    if (lower.length == 1) return tLower.startsWith(lower) || aLower.startsWith(lower);
    if (lower.length < 3) return matchesWordStart(tLower, lower) || matchesWordStart(aLower, lower);
    if (tLower.contains(lower) || aLower.contains(lower) || albLower.contains(lower)) return true;

    final queryWords = lower.split(_whitespaceSplitRegex).where((w) => w.isNotEmpty).toList();
    if (queryWords.isEmpty) return false;
    final songTokens = '$tLower $aLower $albLower'.split(_wordSplitRegex).where((t) => t.isNotEmpty).toList();

    return queryWords.every((qw) {
      if (songTokens.any((t) => t.contains(qw))) return true;
      if (qw.length >= 3) {
        final maxDist = qw.length >= 6 ? 2 : 1;
        return songTokens.any((t) =>
            (t.length - qw.length).abs() <= maxDist &&
            BkTree.levenshteinDistance(t, qw, maxDistance: maxDist) <= maxDist);
      }
      return false;
    });
  }

  /// Direct accessor for the underlying BK-Tree for diagnostic/testing purposes
  static BkTree<String> get bkTree {
    _ensureInitialized();
    return _bkTree;
  }

  /// Dynamically register candidate terms with strict capacity bounding
  static void registerCandidates(Iterable<String> terms) {
    _ensureInitialized();

    // 1. Sanitize and deduplicate incoming terms against existing candidates AND within batch
    final newTerms = <String>[];
    final seenBatch = <String>{};
    void addTerm(String term) {
      final sanitized = Song.sanitize(term).trim();
      if (sanitized.length < 3 || sanitized.length > 35) return;
      final lower = sanitized.toLowerCase();
      if (!_lowercaseCandidateSet.contains(lower) && seenBatch.add(lower)) newTerms.add(sanitized);
      if (IndicRomanizer.hasIndicScript(sanitized)) {
        final r = IndicRomanizer.romanize(sanitized).trim();
        if (r.length >= 3 && r.length <= 35) {
          final rLower = r.toLowerCase();
          if (!_lowercaseCandidateSet.contains(rLower) && seenBatch.add(rLower)) newTerms.add(r);
        }
      }
    }
    for (final term in terms) {
      addTerm(term);
    }

    if (newTerms.isEmpty) return; // Immediate 0ms return! No pruning, zero rebuilds!

    bool needsRebuild = false;

    // Dynamic search candidate insertion with capacity bounding
    if (_dynamicHistory.length + newTerms.length > maxDynamicCandidates) {
      final excess = (_dynamicHistory.length + newTerms.length) - maxDynamicCandidates + 15;
      final pruneCount = excess.clamp(1, _dynamicHistory.length);
      _dynamicHistory.removeRange(0, pruneCount);
      needsRebuild = true;
    }

    for (final term in newTerms) {
      if (_dynamicHistory.length >= maxDynamicCandidates) break;
      _dynamicHistory.add(term);
      _candidateDictionary.add(term);
      _lowercaseCandidateSet.add(term.toLowerCase());
      _normalizedToOriginal[_normKey(term)] = term;
      if (!needsRebuild) {
        _bkTree.insert(term);
        _symSpell.insert(term);
        _trigramIndex.insert(term, payload: term);
      }
    }

    if (needsRebuild) {
      _rebuildAll();
      _correctionCache.clear();
    } else if (CatalogVocabularyService.entities.length <= _candidateDictionary.length) {
      FuzzyEngineRouter.rebuildIndex(_candidateDictionary);
    }
  }

  /// Synchronizes verified library songs (favorites, downloads) into the fuzzy dictionary.
  /// Replaces outdated library entries when favorites/downloads are mutated.
  static void registerLibrarySongs(Iterable<Song> songs) {
    _ensureInitialized();
    final newTerms = <String>{};
    void addTerm(String? raw, int maxLen) {
      if (raw == null || raw.isEmpty) return;
      final s = Song.sanitize(raw).trim();
      if (s.length >= 3 && s.length <= maxLen) {
        newTerms.add(s);
        if (IndicRomanizer.hasIndicScript(s)) {
          final r = IndicRomanizer.romanize(s).trim();
          if (r.length >= 3 && r.length <= maxLen) newTerms.add(r);
        }
      }
    }
    for (final song in songs.take(maxLibraryCandidates)) {
      addTerm(song.title, 35);
      addTerm(song.primaryArtist, 30);
    }

    if (_libraryCandidates.length == newTerms.length && _libraryCandidates.containsAll(newTerms)) return;

    _libraryCandidates..clear()..addAll(newTerms);
    _rebuildAll();
  }

  /// Register verified song titles and primary artists into the dictionary
  static void registerSongs(Iterable<Song> songs, {bool isLibrary = false}) {
    if (isLibrary) {
      registerLibrarySongs(songs);
      return;
    }
    final terms = <String>[];
    for (final song in songs.take(5)) {
      if (song.title.isNotEmpty && song.title.length <= 35) terms.add(song.title);
      if (song.primaryArtist.isNotEmpty && song.primaryArtist.length <= 30) terms.add(song.primaryArtist);
    }
    if (terms.isNotEmpty) registerCandidates(terms);
  }

  static bool _dropsQueryWords(String query, String candidate) {
    final qTokens = query.toLowerCase().split(_whitespaceSplitRegex).where((t) => t.length >= 3).toList();
    if (qTokens.length < 2) return false;
    final cTokens = candidate.toLowerCase().split(_whitespaceSplitRegex).where((t) => t.length >= 3).toList();
    return cTokens.length < qTokens.length;
  }

  /// Evaluate if query contains a typo and locate the best match using O(log N) BK-Tree metric space search
  static FuzzyCorrectionResult? findCorrection(
    String query, {
    bool allowWordByWord = true,
  }) {
    final cleanQuery = Song.sanitize(query).trim();
    if (cleanQuery.length <= 3) return null;

    final lowerQuery = cleanQuery.toLowerCase();
    final cacheKey = '$lowerQuery|w=$allowWordByWord';

    // Check O(1) LRU correction cache
    if (_correctionCache.containsKey(cacheKey)) return _correctionCache.get(cacheKey);

    // Avoid correcting category queries or generic discovery terms (e.g. "Top Tamil Hits")
    if (_genericDiscoveryRegex.hasMatch(cleanQuery)) {
      _correctionCache.put(cacheKey, null);
      return null;
    }
    _ensureInitialized();

    // If exact case-insensitive match already exists, no typo correction is needed
    if (_lowercaseCandidateSet.contains(lowerQuery)) {
      _correctionCache.put(cacheKey, null);
      return null;
    }

    FuzzyCorrectionResult? result;
    try {
      // 0. Native Rust engine fast-path when available and enabled
      if (FuzzyEngineRouter.activeEngineName == 'rust') {
        final rustHits = FuzzyEngineRouter.search(cleanQuery, limit: 3);
        if (rustHits.isNotEmpty) {
          final best = rustHits.first;
          final scorePct = (best.score * 100).round();
          if (scorePct >= 65 &&
              best.id.toLowerCase() != lowerQuery &&
              !_dropsQueryWords(cleanQuery, best.id)) {
            result = FuzzyCorrectionResult(
              original: cleanQuery,
              corrected: best.id,
              score: scorePct,
            );
          }
        }
      }

      // 0a. Ultra-fast O(1) SymSpell typo lookup (< 0.2ms)
      if (result == null) {
        final symSpellMatches = _symSpell.lookup(cleanQuery, maxDistance: 2, limit: 3);
        if (symSpellMatches.isNotEmpty) {
          final best = symSpellMatches.first;
          final resolved = _normalizedToOriginal[best.term] ?? best.term;
          if (best.distance > 0 &&
              resolved.toLowerCase() != lowerQuery &&
              !_dropsQueryWords(cleanQuery, resolved)) {
            final tokenScore = tokenSetRatio(cleanQuery, resolved);
            final weightScore = weightedRatio(cleanQuery, resolved);
            final combinedScore = (((1.0 - (best.distance / cleanQuery.length)) * 100).toInt() + tokenScore + weightScore) ~/ 3;
            if (combinedScore >= 65) {
              result = FuzzyCorrectionResult(original: cleanQuery, corrected: resolved, score: combinedScore);
            }
          }
        }
      }

      // 0a-bis. Word-by-word & artist+song correction before whole-phrase trigram/token-set fallbacks
      // (prevents "anirudh hukm" from losing the song token and collapsing to "Anirudh Ravichander")
      if (result == null && allowWordByWord && cleanQuery.contains(' ')) {
        result = _correctWordByWord(cleanQuery);
      }

      // 0b. Tri-Gram Tanglish phonetic transliteration lookup (< 1.5ms)
      if (result == null) {
        final triMatches = _trigramIndex.search(cleanQuery, threshold: 0.50, limit: 3);
        if (triMatches.isNotEmpty) {
          final best = triMatches.first;
          final resolved = best.payload ?? _normalizedToOriginal[_normKey(best.term)] ?? best.term;
          if (resolved.toLowerCase() != lowerQuery &&
              best.similarity >= 0.55 &&
              !_dropsQueryWords(cleanQuery, resolved)) {
            result = FuzzyCorrectionResult(original: cleanQuery, corrected: resolved, score: (best.similarity * 100).toInt());
          }
        }
      }

      // 1. Fast O(log N) metric space search using Burkhard-Keller Tree (max edit distance <= 2)
      if (result == null) {
        final bkMatches = _bkTree.search(cleanQuery, maxDistance: 2, limit: 5);
        if (bkMatches.isNotEmpty) {
          final best = bkMatches.first;
          final resolved = _normalizedToOriginal[_normKey(best.term)] ?? best.term;
          final tokenScore = tokenSetRatio(cleanQuery, resolved);
          final weightScore = weightedRatio(cleanQuery, resolved);
          final similarityPct = (best.similarity * 100).toInt();
          final combinedScore = (similarityPct + tokenScore + weightScore) ~/ 3;

          if (combinedScore >= 65 &&
              resolved.toLowerCase() != lowerQuery &&
              !_dropsQueryWords(cleanQuery, resolved)) {
            result = FuzzyCorrectionResult(original: cleanQuery, corrected: resolved, score: combinedScore);
          }
        }
      }

      // 2. Token-set fallback for multi-word permutations if edit distance > 2
      if (result == null && cleanQuery.contains(' ')) {
        final List<ExtractedResult<String>> matches = extractTop<String>(
          query: cleanQuery,
          choices: _candidateDictionary.toList(),
          limit: 3,
          cutoff: 70,
        );

        if (matches.isNotEmpty) {
          final best = matches.first;
          final tokenScore = tokenSetRatio(cleanQuery, best.choice);
          final weightScore = weightedRatio(cleanQuery, best.choice);
          final combinedScore = (best.score + tokenScore + weightScore) ~/ 3;

          final queryTokens = lowerQuery.split(_whitespaceSplitRegex).where((t) => t.length > 2).toSet();
          final choiceTokens = best.choice.toLowerCase().split(_whitespaceSplitRegex).where((t) => t.length > 2).toSet();
          final extraTokens = choiceTokens.difference(queryTokens);

          if (combinedScore >= 70 &&
              best.choice.toLowerCase() != lowerQuery &&
              extraTokens.length <= 1 &&
              !_dropsQueryWords(cleanQuery, best.choice)) {
            result = FuzzyCorrectionResult(
              original: cleanQuery,
              corrected: Song.sanitize(best.choice),
              score: combinedScore,
            );
          }
        }
      }
    } catch (e) {
      AppLogger.log('FuzzySearchService', 'Fuzzy correction notice: $e');
    }

    _correctionCache.put(cacheKey, result);
    return result;
  }

  static FuzzyCorrectionResult? _correctWordByWord(String cleanQuery) {
    if (FuzzyEngineRouter.isRustSearchReady) {
      final rustWordHit = FuzzyEngineRouter.correctQueryWords(cleanQuery);
      if (rustWordHit != null) {
        final pct = (rustWordHit.score * 100).round();
        if (pct >= 70 && rustWordHit.id.toLowerCase() != cleanQuery.toLowerCase()) {
          return FuzzyCorrectionResult(
            original: cleanQuery,
            corrected: Song.sanitize(rustWordHit.id),
            score: pct,
          );
        }
      }
    }
    final tokens = cleanQuery.split(_whitespaceSplitRegex).where((t) => t.isNotEmpty).toList();
    if (tokens.length < 2 || tokens.length > 6) return null;

    final correctedTokens = <String>[];
    int changedCount = 0;
    int knownOrMatchedCount = 0;

    for (final rawTok in tokens) {
      final lowerTok = rawTok.toLowerCase();
      if (_lowercaseCandidateSet.contains(lowerTok) ||
          _localKnownWords.contains(lowerTok) ||
          CatalogVocabularyService.isKnownWord(lowerTok)) {
        correctedTokens.add(rawTok);
        knownOrMatchedCount++;
        continue;
      }

      if (lowerTok.length < 4) {
        correctedTokens.add(rawTok);
        continue;
      }

      String? replacement = CatalogVocabularyService.bestWordCorrection(lowerTok);
      if (replacement == null) {
        final maxDist = lowerTok.length >= 6 ? 2 : 1;
        final hits = _localWordSymSpell.lookup(lowerTok, maxDistance: maxDist, limit: 3);
        if (hits.isNotEmpty && hits.first.distance > 0 && hits.first.term != lowerTok) {
          replacement = _localWordCasing[hits.first.term] ?? hits.first.term;
        }
      }

      if (replacement != null &&
          replacement.toLowerCase() != lowerTok &&
          weightedRatio(lowerTok, replacement.toLowerCase()) >= 75) {
        final formatted = rawTok == lowerTok ? replacement.toLowerCase() : replacement;
        correctedTokens.add(formatted);
        changedCount++;
        knownOrMatchedCount++;
      } else {
        correctedTokens.add(rawTok);
      }
    }

    if (changedCount == 0 || knownOrMatchedCount == 0) return null;
    final corrected = correctedTokens.join(' ');
    if (corrected.toLowerCase() == cleanQuery.toLowerCase()) return null;

    final score = weightedRatio(cleanQuery, corrected);
    if (score < 70) return null;
    return FuzzyCorrectionResult(
      original: cleanQuery,
      corrected: Song.sanitize(corrected),
      score: score,
    );
  }

  /// Asynchronous, non-blocking typo correction evaluated off the UI thread
  static Future<FuzzyCorrectionResult?> findCorrectionAsync(String query) async {
    final clean = Song.sanitize(query).trim();
    if (clean.length <= 3) return null;
    final lower = clean.toLowerCase();
    final cacheKey = '$lower|w=true';
    if (_correctionCache.containsKey(cacheKey)) return _correctionCache.get(cacheKey);
    _ensureInitialized();
    if (_lowercaseCandidateSet.contains(lower)) {
      _correctionCache.put(cacheKey, null);
      return null;
    }
    if (_genericDiscoveryRegex.hasMatch(clean)) {
      _correctionCache.put(cacheKey, null);
      return null;
    }

    // 0. Non-blocking Rust async fast-path when catalog exceeds 5,000 entries
    if (FuzzyEngineRouter.isRustSearchReady && FuzzyEngineRouter.indexedCount > 5000) {
      final hits = await FuzzyEngineRouter.searchAsync(clean, limit: 3);
      if (hits.isNotEmpty) {
        final best = hits.first;
        final scorePct = (best.score * 100).round();
        if (scorePct >= 65 &&
            best.id.toLowerCase() != lower &&
            !_dropsQueryWords(clean, best.id)) {
          final res = FuzzyCorrectionResult(
            original: clean,
            corrected: best.id,
            score: scorePct,
          );
          _correctionCache.put(cacheKey, res);
          return res;
        }
      }
    }

    // 1. Fast O(1) SymSpell & O(log N) BK-Tree check (< 1ms)
    final fastResult = findCorrection(query);
    if (fastResult != null) {
      _correctionCache.put(cacheKey, fastResult);
      return fastResult;
    }

    // 2. Heavy multi-word token permutations fallback offloaded to Isolate
    if (clean.contains(' ')) {
      final matches = await extractTopAsync(
        query: clean,
        choices: _candidateDictionary.toList(growable: false),
        limit: 3,
        cutoff: 70,
      );
      if (matches.isNotEmpty) {
        final best = matches.first;
        final tokenScore = tokenSetRatio(clean, best.choice);
        final weightScore = weightedRatio(clean, best.choice);
        final combinedScore = (best.score + tokenScore + weightScore) ~/ 3;

        final queryTokens = lower.split(_whitespaceSplitRegex).where((t) => t.length > 2).toSet();
        final choiceTokens = best.choice.toLowerCase().split(_whitespaceSplitRegex).where((t) => t.length > 2).toSet();
        final extraTokens = choiceTokens.difference(queryTokens);

        if (combinedScore >= 70 &&
            best.choice.toLowerCase() != lower &&
            extraTokens.length <= 1 &&
            !_dropsQueryWords(clean, best.choice)) {
          final res = FuzzyCorrectionResult(
            original: clean,
            corrected: Song.sanitize(best.choice),
            score: combinedScore,
          );
          _correctionCache.put(cacheKey, res);
          return res;
        }
      }
    }

    _correctionCache.put(cacheKey, null);
    return null;
  }

  /// Execute fallback search using fuzzy corrected query if primary search produced 0 results
  static Future<List<Song>> executeFallbackSearch(String originalQuery, {String? language}) async {
    final correction = await findCorrectionAsync(originalQuery);
    if (correction == null) return [];
    final effectiveLang = (language != null && language.isNotEmpty && language.toLowerCase() != 'all') ? language : null;
    return await SaavnClient.search(correction.corrected, limit: 20, language: effectiveLang);
  }
}
