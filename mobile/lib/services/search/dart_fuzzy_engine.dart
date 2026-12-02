import '../../core/dsa/bk_tree.dart';
import '../../core/dsa/string_similarity.dart';
import '../../core/dsa/symspell.dart';
import '../../core/dsa/trigram_index.dart';
import 'fuzzy_engine_interface.dart';

/// Pure-Dart implementation of [FuzzyEngine] backed by existing DSA structures.
class DartFuzzyEngine implements FuzzyEngine {
  static final RegExp _wordSplitRegex = RegExp(r'[\s,._\-!?/\\&|:;()\[\]{}"]+');

  BkTree<String> _bkTree = BkTree<String>();
  SymSpell _symSpell = SymSpell(maxEditDistance: 2);
  TrigramIndex<String> _trigramIndex = TrigramIndex<String>();
  final Map<String, String> _normToId = {};
  final Map<String, String> _idToText = {};
  final Set<String> _lowercaseTerms = <String>{};

  @override
  String get name => 'dart';

  @override
  bool get isAvailable => true;

  @override
  Future<bool> init() async => true;

  static String _normKey(String s) => s.toLowerCase().replaceAll(_wordSplitRegex, '');

  @override
  Future<int> buildIndex(List<FuzzyCatalogEntry> entries) async {
    final nextBk = BkTree<String>();
    final nextSym = SymSpell(maxEditDistance: 2);
    final nextTri = TrigramIndex<String>();
    _normToId.clear();
    _idToText.clear();
    _lowercaseTerms.clear();

    for (final entry in entries) {
      final term = entry.text.trim();
      if (term.isEmpty) continue;
      _idToText[entry.id] = term;
      _normToId[_normKey(term)] = entry.id;
      _lowercaseTerms.add(term.toLowerCase());
      nextBk.insert(term);
      nextSym.insert(term);
      nextTri.insert(term, payload: entry.id);
    }

    _bkTree = nextBk;
    _symSpell = nextSym;
    _trigramIndex = nextTri;
    return _idToText.length;
  }

  @override
  List<FuzzyEngineHit> search(String query, {int limit = 10}) {
    final clean = query.trim();
    if (clean.isEmpty || limit <= 0 || _idToText.isEmpty) return const [];
    final lower = clean.toLowerCase();
    final scores = <String, double>{};

    void record(String id, double score) {
      final prev = scores[id];
      if (prev == null || score > prev) {
        scores[id] = score.clamp(0.0, 1.0);
      }
    }

    for (final m in _symSpell.lookup(clean, maxDistance: 2, limit: limit)) {
      final id = _normToId[_normKey(m.term)];
      if (id == null) continue;
      final text = _idToText[id] ?? m.term;
      final s = ((1.0 - (m.distance / clean.length.clamp(1, 100))) +
              tokenSetRatio(clean, text) / 100.0 +
              weightedRatio(clean, text) / 100.0) /
          3.0;
      record(id, s);
    }

    for (final m in _trigramIndex.search(clean, threshold: 0.45, limit: limit)) {
      final id = m.payload ?? _normToId[_normKey(m.term)];
      if (id != null) record(id, m.similarity);
    }

    for (final m in _bkTree.search(clean, maxDistance: 2, limit: limit)) {
      final id = _normToId[_normKey(m.term)];
      if (id == null) continue;
      final text = _idToText[id] ?? m.term;
      final s = (m.similarity +
              tokenSetRatio(clean, text) / 100.0 +
              weightedRatio(clean, text) / 100.0) /
          3.0;
      record(id, s);
    }

    if (scores.isEmpty) {
      for (final entry in _idToText.entries) {
        if (entry.value.toLowerCase().contains(lower)) {
          record(entry.key, entry.value.toLowerCase() == lower ? 1.0 : 0.85);
        }
      }
    }

    final hits = scores.entries
        .map((e) => FuzzyEngineHit(id: e.key, score: e.value))
        .toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return hits.take(limit).toList(growable: false);
  }
}
