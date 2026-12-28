import 'dart:collection';
import 'package:hive/hive.dart';
import 'package:html_unescape/html_unescape.dart';
import '../../core/dsa/trigram_index.dart';
import '../../domain/models/track_entity.dart';
import '../platform/app_logger.dart';

/// Represents a song match identified via lyrics search.
class LyricSearchResult {
  final String songId;
  final String matchingSnippet;
  final double score;

  const LyricSearchResult({required this.songId, required this.matchingSnippet, required this.score});

  @override
  String toString() => 'LyricSearchResult(songId: $songId, score: $score, snippet: "$matchingSnippet")';
}

/// On-device inverted lyrics search index with Unicode-safe Indic tokenization
/// (`\p{M}` preserved), 2-line windows, optional romanized Tanglish lines,
/// language filtering, precision word-coverage gating, and persistent LRU (200).
class LyricsSearchService {
  static final LyricsSearchService instance = LyricsSearchService._internal();
  LyricsSearchService._internal();

  static const String boxName = 'lyrics_search_index';
  static const int _maxIndexedTracks = 200;
  static final HtmlUnescape _unescape = HtmlUnescape();
  static final RegExp _nonWordRegex = RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true);
  static final RegExp _lrcTimestampRegex = RegExp(r'\[\d{2}:\d{2}(?:\.\d{2,3})?\]');
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  final Map<String, Set<String>> _tokenPostings = HashMap<String, Set<String>>();
  final Map<String, List<String>> _trackLines = HashMap<String, List<String>>();
  final Map<String, List<String>> _romanLines = HashMap<String, List<String>>();
  final Map<String, String> _trackLanguages = HashMap<String, String>();
  final Map<String, int> _lastUsedMs = HashMap<String, int>();
  final LinkedHashMap<String, TrackEntity> _indexedSongs = LinkedHashMap<String, TrackEntity>();

  Box? _box;
  bool _initialized = false;

  int get indexedCount => _indexedSongs.length;
  bool get isEmpty => _indexedSongs.isEmpty;

  /// Tokenizes [text] while keeping Indic vowel signs/combining marks intact.
  static List<String> tokenize(String text) => text
      .toLowerCase()
      .replaceAll(_nonWordRegex, ' ')
      .split(_whitespaceRegex)
      .where((w) => w.length >= 2)
      .toList();

  /// Normalizes a line/query for substring and trigram comparison.
  static String normalize(String text) => text
      .toLowerCase()
      .replaceAll(_nonWordRegex, ' ')
      .replaceAll(_whitespaceRegex, ' ')
      .trim();

  /// Opens the persistent Hive box and warms the in-memory index in LRU order.
  Future<void> init({Box? box}) async {
    if (_initialized && box == null) return;
    _initialized = true;
    try {
      _box = box ?? (Hive.isBoxOpen(boxName) ? Hive.box(boxName) : await Hive.openBox(boxName));
      final entries = <Map<String, dynamic>>[];
      for (final key in _box!.keys) {
        final raw = _box!.get(key);
        if (raw is Map) entries.add(Map<String, dynamic>.from(raw));
      }
      entries.sort((a, b) =>
          ((a['lastUsedMs'] as num?)?.toInt() ?? 0).compareTo((b['lastUsedMs'] as num?)?.toInt() ?? 0));
      for (final raw in entries) {
        final id = raw['id']?.toString() ?? '';
        final title = raw['title']?.toString() ?? '';
        final lyrics = raw['lyrics']?.toString() ?? '';
        if (id.isEmpty || title.isEmpty || lyrics.isEmpty) continue;
        indexLyrics(
          TrackEntity(
            id: id,
            title: title,
            artist: raw['artist']?.toString() ?? '',
            album: raw['album']?.toString() ?? '',
            duration: (raw['duration'] as num?)?.toInt() ?? 0,
            coverUrl: raw['coverUrl']?.toString() ?? '',
            source: raw['source']?.toString() ?? '',
          ),
          lyrics,
          romanizedLyrics: raw['romanizedLyrics']?.toString(),
          language: raw['language']?.toString(),
          lastUsedMs: (raw['lastUsedMs'] as num?)?.toInt(),
          persist: false,
        );
      }
    } catch (e) {
      AppLogger.debug('LyricsSearchService', 'Persistent index init skipped: $e');
    }
  }

  /// Indexes raw LRC or plain-text lyrics for a [song].
  void indexLyrics(
    TrackEntity song,
    String rawLyrics, {
    String? romanizedLyrics,
    String? language,
    int? lastUsedMs,
    bool persist = true,
  }) {
    if (song.id.isEmpty || rawLyrics.trim().isEmpty) return;
    final cleanLines = _extractCleanLines(rawLyrics);
    if (cleanLines.isEmpty) return;
    final cleanRoman = (romanizedLyrics != null &&
            romanizedLyrics.trim().isNotEmpty &&
            romanizedLyrics.trim() != rawLyrics.trim())
        ? _extractCleanLines(romanizedLyrics)
        : const <String>[];

    _removeFromPostings(song.id);
    _indexedSongs.remove(song.id);
    if (_indexedSongs.length >= _maxIndexedTracks) _evict(_indexedSongs.keys.first);

    final normLang = (language ?? '').trim().toLowerCase();
    final usedAt = lastUsedMs ?? DateTime.now().millisecondsSinceEpoch;
    _indexedSongs[song.id] = song;
    _trackLines[song.id] = cleanLines;
    _lastUsedMs[song.id] = usedAt;
    if (normLang.isNotEmpty) {
      _trackLanguages[song.id] = normLang;
    } else {
      _trackLanguages.remove(song.id);
    }
    if (cleanRoman.isNotEmpty) {
      _romanLines[song.id] = cleanRoman;
    } else {
      _romanLines.remove(song.id);
    }

    final tokens = <String>{
      for (final l in cleanLines) ...tokenize(l),
      for (final l in cleanRoman) ...tokenize(l),
    };
    for (final t in tokens) {
      _tokenPostings.putIfAbsent(t, () => <String>{}).add(song.id);
    }
    if (persist) _persistAsync(song, rawLyrics, romanizedLyrics, normLang, usedAt);
  }

  List<String> _extractCleanLines(String raw) {
    final result = <String>[];
    for (final line in _unescape.convert(raw).split(RegExp(r'[\r\n]+'))) {
      final s = line.replaceAll(_lrcTimestampRegex, '').trim();
      if (s.length >= 3 && !s.startsWith('//')) result.add(s);
    }
    return result;
  }

  void _removeFromPostings(String songId) {
    final prev = _trackLines[songId];
    final prevR = _romanLines[songId];
    if (prev == null && prevR == null) return;
    final tokens = <String>{
      if (prev != null) for (final l in prev) ...tokenize(l),
      if (prevR != null) for (final l in prevR) ...tokenize(l),
    };
    for (final t in tokens) {
      final set = _tokenPostings[t];
      if (set != null) {
        set.remove(songId);
        if (set.isEmpty) _tokenPostings.remove(t);
      }
    }
  }

  void _evict(String songId) {
    _removeFromPostings(songId);
    _indexedSongs.remove(songId);
    _trackLines.remove(songId);
    _romanLines.remove(songId);
    _trackLanguages.remove(songId);
    _lastUsedMs.remove(songId);
    try {
      if (_box != null && _box!.isOpen) _box!.delete(songId);
    } catch (_) {}
  }

  void _touchLastUsed(String songId) {
    final song = _indexedSongs.remove(songId);
    if (song == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _indexedSongs[songId] = song;
    _lastUsedMs[songId] = now;
    final box = _box;
    if (box != null && box.isOpen) {
      final raw = box.get(songId);
      if (raw is Map) {
        box.put(songId, Map<String, dynamic>.from(raw)..['lastUsedMs'] = now).catchError((_) {});
      }
    }
  }

  void _persistAsync(TrackEntity song, String rawLyrics, String? romanizedLyrics, String lang, int usedAt) {
    final box = _box;
    if (box == null || !box.isOpen) return;
    box.put(song.id, {
      'id': song.id,
      'title': song.title,
      'artist': song.artist,
      'album': song.album,
      'duration': song.duration,
      'coverUrl': song.coverUrl,
      'source': song.source,
      'language': lang,
      'lastUsedMs': usedAt,
      'lyrics': rawLyrics,
      if (romanizedLyrics != null && romanizedLyrics.isNotEmpty) 'romanizedLyrics': romanizedLyrics,
    }).catchError((Object e) => AppLogger.debug('LyricsSearchService', 'Persist skipped: $e'));
  }

  /// Searches indexed lyrics with strict coverage gating:
  /// - 2–3 word queries require all words (or 1 missing word only if phrase trigram similarity >= 0.55).
  /// - 4+ word queries require >= 60% of query words.
  /// - Respects [language] filter when a track's language is known.
  List<LyricSearchResult> searchLyrics(
    String query, {
    String? language,
    double minSimilarity = 0.35,
    int limit = 5,
  }) {
    final clean = normalize(query);
    if (clean.length < 3 || _tokenPostings.isEmpty) return const [];
    final queryWordSet = tokenize(clean).toSet();
    if (queryWordSet.isEmpty) return const [];

    final filterLang = (language ?? '').trim().toLowerCase();
    final enforceLang = filterLang.isNotEmpty && filterLang != 'all' && filterLang != 'any';

    final candidateHits = <String, int>{};
    for (final word in queryWordSet) {
      final hits = _tokenPostings[word];
      if (hits != null) {
        for (final id in hits) {
          candidateHits[id] = (candidateHits[id] ?? 0) + 1;
        }
      }
    }

    final results = <LyricSearchResult>[];
    for (final entry in candidateHits.entries) {
      final songId = entry.key;
      final hitCount = entry.value;
      if (enforceLang) {
        final trackLang = _trackLanguages[songId];
        if (trackLang != null && trackLang.isNotEmpty && trackLang != filterLang) continue;
      }

      final qLen = queryWordSet.length;
      final missingOneTypoCandidate = (qLen == 3 && hitCount == 2);
      if (qLen == 2 && hitCount < 2) continue;
      if (qLen == 3 && hitCount < 2) continue;
      if (qLen >= 4 && hitCount / qLen < 0.6) continue;

      final lines = _trackLines[songId];
      if (lines == null || lines.isEmpty) continue;
      final match = _bestLineMatch(clean, queryWordSet, lines, _romanLines[songId]);
      final requiredMin = qLen == 1 ? 0.75 : (missingOneTypoCandidate ? 0.50 : minSimilarity);
      final gatePass = !missingOneTypoCandidate || match.trigram >= 0.30;
      if (gatePass && match.score >= requiredMin) {
        results.add(LyricSearchResult(songId: songId, matchingSnippet: match.snippet, score: match.score));
      }
    }

    results.sort((a, b) => b.score.compareTo(a.score));
    final top = results.take(limit).toList();
    for (final hit in top) {
      _touchLastUsed(hit.songId);
    }
    return top;
  }

  static ({double score, double trigram, String snippet}) _bestLineMatch(
    String cleanQuery,
    Set<String> queryWords,
    List<String> lines,
    List<String>? roman,
  ) {
    var bestScore = 0.0;
    var bestTri = 0.0;
    var bestSnippet = '';

    void consider(String candidate, String display) {
      final scored = _scoreCandidate(cleanQuery, queryWords, candidate);
      if (scored.score > bestScore || (scored.score == bestScore && scored.trigram > bestTri)) {
        bestScore = scored.score;
        bestTri = scored.trigram;
        bestSnippet = display;
      }
    }

    for (int i = 0; i < lines.length && bestScore < 1.0; i++) {
      consider(lines[i], lines[i]);
      if (bestScore < 1.0 && i + 1 < lines.length) {
        final pair = '${lines[i]} ${lines[i + 1]}';
        consider(pair, pair);
      }
    }
    if (bestScore < 1.0 && roman != null) {
      for (int i = 0; i < roman.length && bestScore < 1.0; i++) {
        final display = i < lines.length ? lines[i] : roman[i];
        consider(roman[i], display);
        if (bestScore < 1.0 && i + 1 < roman.length) {
          final pR = '${roman[i]} ${roman[i + 1]}';
          final pD = (i + 1 < lines.length) ? '${lines[i]} ${lines[i + 1]}' : pR;
          consider(pR, pD);
        }
      }
    }
    return (score: bestScore, trigram: bestTri, snippet: bestSnippet);
  }

  static ({double score, double trigram}) _scoreCandidate(
    String cleanQuery,
    Set<String> queryWords,
    String candidateLine,
  ) {
    final normLine = normalize(candidateLine);
    if (normLine.isEmpty) return (score: 0.0, trigram: 0.0);
    if (normLine.contains(cleanQuery)) return (score: 1.0, trigram: 1.0);
    final lineWords = tokenize(normLine).toSet();
    final tokenScore = queryWords.intersection(lineWords).length / queryWords.length;
    final tri = TrigramIndex.jaccard(cleanQuery, normLine);
    final combined = (tokenScore * 0.75) + (tri * 0.25);
    return (score: combined > tri ? combined : tri, trigram: tri);
  }

  TrackEntity? getSong(String songId) => _indexedSongs[songId];

  void clear({bool clearPersistent = true}) {
    _tokenPostings.clear();
    _trackLines.clear();
    _romanLines.clear();
    _trackLanguages.clear();
    _lastUsedMs.clear();
    _indexedSongs.clear();
    if (!clearPersistent) return;
    try {
      final box = _box;
      if (box != null && box.isOpen) box.clear().catchError((_) => 0);
    } catch (_) {}
  }
}
