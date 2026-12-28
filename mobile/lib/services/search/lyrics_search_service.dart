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

  const LyricSearchResult({
    required this.songId,
    required this.matchingSnippet,
    required this.score,
  });

  @override
  String toString() =>
      'LyricSearchResult(songId: $songId, score: $score, snippet: "$matchingSnippet")';
}

/// High-Performance On-Device Inverted Lyrics Search Index.
///
/// Features:
/// - Unicode-safe tokenization preserving combining vowel signs (`\p{M}`) for
///   Tamil, Hindi, Telugu, Malayalam, and other Indic scripts.
/// - Single-line and consecutive 2-line sliding-window matching.
/// - Optional romanized/English secondary text so Tanglish queries match
///   native-script lyrics.
/// - Combined exact substring, token-overlap, and trigram Jaccard scoring.
/// - Optional Hive persistence (bounded LRU, max 200 tracks).
class LyricsSearchService {
  static final LyricsSearchService instance = LyricsSearchService._internal();
  LyricsSearchService._internal();

  static const String boxName = 'lyrics_search_index';
  static const int _maxIndexedTracks = 200;
  static final HtmlUnescape _unescape = HtmlUnescape();

  /// Preserves letters (\p{L}), combining vowel signs/marks (\p{M}), digits (\p{N}), and spaces.
  static final RegExp _nonWordRegex = RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true);
  static final RegExp _lrcTimestampRegex = RegExp(r'\[\d{2}:\d{2}(?:\.\d{2,3})?\]');
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  // Inverted index: normalized token -> set of song IDs
  final Map<String, Set<String>> _tokenPostings = HashMap<String, Set<String>>();
  // Track lines store: songId -> list of clean lyric lines (original script)
  final Map<String, List<String>> _trackLines = HashMap<String, List<String>>();
  // Optional parallel romanized lines for Tanglish matching
  final Map<String, List<String>> _romanLines = HashMap<String, List<String>>();
  // Insertion-ordered LRU map of indexed songs
  final LinkedHashMap<String, TrackEntity> _indexedSongs = LinkedHashMap<String, TrackEntity>();

  Box? _box;
  bool _initialized = false;

  int get indexedCount => _indexedSongs.length;
  bool get isEmpty => _indexedSongs.isEmpty;

  /// Tokenizes [text] while keeping Indic vowel signs/combining marks intact.
  static List<String> tokenize(String text) {
    return text
        .toLowerCase()
        .replaceAll(_nonWordRegex, ' ')
        .split(_whitespaceRegex)
        .where((w) => w.length >= 2)
        .toList();
  }

  /// Normalizes a line/query for substring and trigram comparison.
  static String normalize(String text) {
    return text
        .toLowerCase()
        .replaceAll(_nonWordRegex, ' ')
        .replaceAll(_whitespaceRegex, ' ')
        .trim();
  }

  /// Opens the persistent Hive box (if available) and warms the in-memory index.
  Future<void> init({Box? box}) async {
    if (_initialized && box == null) return;
    _initialized = true;
    try {
      _box = box ??
          (Hive.isBoxOpen(boxName) ? Hive.box(boxName) : await Hive.openBox(boxName));
      for (final key in _box!.keys) {
        final raw = _box!.get(key);
        if (raw is! Map) continue;
        final id = raw['id']?.toString() ?? '';
        final title = raw['title']?.toString() ?? '';
        final lyrics = raw['lyrics']?.toString() ?? '';
        if (id.isEmpty || title.isEmpty || lyrics.isEmpty) continue;
        final track = TrackEntity(
          id: id,
          title: title,
          artist: raw['artist']?.toString() ?? '',
          album: raw['album']?.toString() ?? '',
          duration: (raw['duration'] as num?)?.toInt() ?? 0,
          coverUrl: raw['coverUrl']?.toString() ?? '',
          source: raw['source']?.toString() ?? 'saavn',
        );
        indexLyrics(
          track,
          lyrics,
          romanizedLyrics: raw['romanizedLyrics']?.toString(),
          persist: false,
        );
      }
    } catch (e) {
      AppLogger.debug('LyricsSearchService', 'Persistent index init skipped: $e');
    }
  }

  /// Indexes raw LRC or plain-text lyrics for a [song].
  /// Pass [romanizedLyrics] when available so Tanglish queries can match native-script lyrics.
  void indexLyrics(
    TrackEntity song,
    String rawLyrics, {
    String? romanizedLyrics,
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

    // Remove stale postings if re-indexing the same song
    _removeFromPostings(song.id);

    // Enforce bounded LRU capacity
    _indexedSongs.remove(song.id);
    if (_indexedSongs.length >= _maxIndexedTracks) {
      final oldestId = _indexedSongs.keys.first;
      _evict(oldestId);
    }

    _indexedSongs[song.id] = song;
    _trackLines[song.id] = cleanLines;
    if (cleanRoman.isNotEmpty) {
      _romanLines[song.id] = cleanRoman;
    } else {
      _romanLines.remove(song.id);
    }

    final Set<String> songTokens = <String>{};
    for (final line in cleanLines) {
      songTokens.addAll(tokenize(line));
    }
    for (final line in cleanRoman) {
      songTokens.addAll(tokenize(line));
    }
    for (final token in songTokens) {
      _tokenPostings.putIfAbsent(token, () => <String>{}).add(song.id);
    }

    if (persist) {
      _persistAsync(song, rawLyrics, romanizedLyrics);
    }
  }

  List<String> _extractCleanLines(String raw) {
    final unescaped = _unescape.convert(raw);
    final result = <String>[];
    for (final line in unescaped.split(RegExp(r'[\r\n]+'))) {
      final stripped = line.replaceAll(_lrcTimestampRegex, '').trim();
      if (stripped.isEmpty || stripped.startsWith('//') || stripped.length < 3) continue;
      result.add(stripped);
    }
    return result;
  }

  void _removeFromPostings(String songId) {
    final prevLines = _trackLines[songId];
    final prevRoman = _romanLines[songId];
    if (prevLines == null && prevRoman == null) return;
    final tokens = <String>{};
    if (prevLines != null) {
      for (final l in prevLines) {
        tokens.addAll(tokenize(l));
      }
    }
    if (prevRoman != null) {
      for (final l in prevRoman) {
        tokens.addAll(tokenize(l));
      }
    }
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
    try {
      if (_box != null && _box!.isOpen) {
        _box!.delete(songId);
      }
    } catch (_) {}
  }

  void _persistAsync(TrackEntity song, String rawLyrics, String? romanizedLyrics) {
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
      'lyrics': rawLyrics,
      if (romanizedLyrics != null && romanizedLyrics.isNotEmpty)
        'romanizedLyrics': romanizedLyrics,
    }).catchError((Object e) {
      AppLogger.debug('LyricsSearchService', 'Persist skipped: $e');
    });
  }

  /// Searches indexed lyrics for matching query tokens using single lines,
  /// consecutive 2-line windows, and optional romanized (Tanglish) lines.
  List<LyricSearchResult> searchLyrics(
    String query, {
    double minSimilarity = 0.35,
    int limit = 5,
  }) {
    final clean = normalize(query);
    if (clean.length < 3 || _tokenPostings.isEmpty) return const [];

    final queryWords = tokenize(clean);
    if (queryWords.isEmpty) return const [];
    final queryWordSet = queryWords.toSet();

    // 1. Gather candidate songs containing any query word
    final Map<String, int> candidateHits = <String, int>{};
    for (final word in queryWordSet) {
      final hits = _tokenPostings[word];
      if (hits != null) {
        for (final songId in hits) {
          candidateHits[songId] = (candidateHits[songId] ?? 0) + 1;
        }
      }
    }

    final List<LyricSearchResult> results = [];

    // 2. Score single lines and consecutive 2-line pairs within each candidate
    for (final entry in candidateHits.entries) {
      final songId = entry.key;
      final lines = _trackLines[songId];
      if (lines == null || lines.isEmpty) continue;

      final roman = _romanLines[songId];
      var bestSnippet = '';
      var bestScore = 0.0;

      // Score original lines (single + 2-line pair)
      for (int i = 0; i < lines.length; i++) {
        final s1 = _scoreCandidate(clean, queryWordSet, lines[i]);
        if (s1 > bestScore) {
          bestScore = s1;
          bestSnippet = lines[i];
        }
        if (bestScore >= 1.0) break;

        if (i + 1 < lines.length) {
          final pair = '${lines[i]} ${lines[i + 1]}';
          final s2 = _scoreCandidate(clean, queryWordSet, pair);
          if (s2 > bestScore) {
            bestScore = s2;
            bestSnippet = pair;
          }
        }
        if (bestScore >= 1.0) break;
      }

      // Score romanized lines (maps match back to original snippet when index aligns)
      if (bestScore < 1.0 && roman != null && roman.isNotEmpty) {
        for (int i = 0; i < roman.length; i++) {
          final display = i < lines.length ? lines[i] : roman[i];
          final s1 = _scoreCandidate(clean, queryWordSet, roman[i]);
          if (s1 > bestScore) {
            bestScore = s1;
            bestSnippet = display;
          }
          if (i + 1 < roman.length) {
            final pairRoman = '${roman[i]} ${roman[i + 1]}';
            final pairDisplay = (i + 1 < lines.length) ? '${lines[i]} ${lines[i + 1]}' : pairRoman;
            final s2 = _scoreCandidate(clean, queryWordSet, pairRoman);
            if (s2 > bestScore) {
              bestScore = s2;
              bestSnippet = pairDisplay;
            }
          }
          if (bestScore >= 1.0) break;
        }
      }

      if (bestScore >= minSimilarity) {
        results.add(
          LyricSearchResult(
            songId: songId,
            matchingSnippet: bestSnippet,
            score: bestScore,
          ),
        );
      }
    }

    results.sort((a, b) => b.score.compareTo(a.score));
    return results.take(limit).toList();
  }

  static double _scoreCandidate(String cleanQuery, Set<String> queryWords, String candidateLine) {
    final normLine = normalize(candidateLine);
    if (normLine.isEmpty) return 0.0;
    if (normLine.contains(cleanQuery)) return 1.0;

    final lineWords = tokenize(normLine).toSet();
    final exactOverlap = queryWords.intersection(lineWords).length;
    final tokenScore = exactOverlap / queryWords.length;

    // Trigram Jaccard catches minor spelling/typo differences.
    final trigramScore = TrigramIndex.jaccard(cleanQuery, normLine);
    final combined = (tokenScore * 0.75) + (trigramScore * 0.25);
    return combined > trigramScore ? combined : trigramScore;
  }

  /// Retrieves the track entity for an indexed song.
  TrackEntity? getSong(String songId) => _indexedSongs[songId];

  /// Clears the lyrics search index (in-memory and persistent box).
  void clear({bool clearPersistent = true}) {
    _tokenPostings.clear();
    _trackLines.clear();
    _romanLines.clear();
    _indexedSongs.clear();
    if (!clearPersistent) return;
    try {
      final box = _box;
      if (box != null && box.isOpen) {
        box.clear().catchError((_) => 0);
      }
    } catch (_) {}
  }
}
