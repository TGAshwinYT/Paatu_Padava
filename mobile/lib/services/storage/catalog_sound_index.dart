import 'package:sqflite/sqflite.dart';
import '../../core/dsa/indic_phonetic_key.dart';
import '../../domain/models/song.dart';
import '../platform/app_logger.dart';

/// Bounded in-memory phonetic index over up to [maxEntries] recently seen and
/// cataloged songs for sub-millisecond sound-key matching ("punjiri" -> "Punchiri").
class CatalogSoundIndex {
  CatalogSoundIndex._();

  static const int maxEntries = 2000;
  static final Map<String, Song> _songsById = <String, Song>{};
  static final Map<String, Set<String>> _byWordKey = <String, Set<String>>{};
  static final Map<String, String> _titleSoundKeys = <String, String>{};

  static int get size => _songsById.length;

  /// Indexes a batch of songs, evicting the oldest entries past [maxEntries].
  static void indexSongs(Iterable<Song> songs) {
    for (final song in songs) {
      if (song.id.isEmpty || song.title.trim().isEmpty) continue;
      final existing = _songsById.remove(song.id);
      if (existing != null) {
        _removePostings(existing);
      } else if (_songsById.length >= maxEntries) {
        _evictOldest();
      }
      _songsById[song.id] = song;
      final titleKey = IndicPhoneticKey.toSoundKey(song.title);
      _titleSoundKeys[song.id] = titleKey;
      for (final tok in IndicPhoneticKey.toTokenKeys('${song.title} ${song.artist} ${song.album}')) {
        if (tok.length < 2) continue;
        (_byWordKey[tok] ??= <String>{}).add(song.id);
      }
    }
  }

  /// Hydrates the phonetic index from persisted SQLite catalog rows on startup
  /// so offline phonetic search works immediately after an app restart.
  static Future<void> hydrateFromDatabase(Database db) async {
    try {
      final rows = await db.query(
        'songs',
        columns: ['id', 'title', 'movie_title', 'composer', 'singers', 'duration', 'cover_url', 'source', 'language'],
        orderBy: 'created_at DESC',
        limit: maxEntries,
      );
      final restored = rows.reversed.map((r) {
        final singers = (r['singers']?.toString() ?? '').trim();
        final composer = (r['composer']?.toString() ?? '').trim();
        return Song(
          id: r['id']?.toString() ?? '',
          title: r['title']?.toString() ?? '',
          artist: singers.isNotEmpty ? singers : composer,
          album: r['movie_title']?.toString() ?? '',
          duration: (r['duration'] as num?)?.toInt() ?? 0,
          coverUrl: r['cover_url']?.toString() ?? '',
          source: r['source']?.toString() ?? 'saavn',
          language: r['language']?.toString(),
        );
      }).toList();
      indexSongs(restored);
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'CatalogSoundIndex.hydrateFromDatabase');
      rethrow;
    }
  }

  static void _removePostings(Song removed) {
    _titleSoundKeys.remove(removed.id);
    for (final tok in IndicPhoneticKey.toTokenKeys('${removed.title} ${removed.artist} ${removed.album}')) {
      final bucket = _byWordKey[tok];
      if (bucket != null) {
        bucket.remove(removed.id);
        if (bucket.isEmpty) _byWordKey.remove(tok);
      }
    }
  }

  static void _evictOldest() {
    if (_songsById.isEmpty) return;
    final oldestId = _songsById.keys.first;
    final removed = _songsById.remove(oldestId);
    if (removed != null) _removePostings(removed);
  }

  /// Searches indexed songs by sound-key exact, prefix, and edit-distance <= 1.
  static List<Song> search(String query, {int limit = 15, String? language}) {
    final qKey = IndicPhoneticKey.toSoundKey(query);
    if (qKey.isEmpty || _songsById.isEmpty) return const [];
    final qTokens = qKey.split(' ').where((t) => t.length >= 2).toList();
    if (qTokens.isEmpty) return const [];

    final langFilter = (language != null && language.isNotEmpty && language.toLowerCase() != 'all')
        ? language.toLowerCase()
        : null;

    final scores = <String, double>{};
    for (final qTok in qTokens) {
      final exactIds = _byWordKey[qTok];
      if (exactIds != null) {
        for (final id in exactIds) {
          scores[id] = (scores[id] ?? 0.0) + 1.0;
        }
      }
      if (qTok.length >= 3) {
        for (final entry in _byWordKey.entries) {
          if (entry.key == qTok) continue;
          if (entry.key.startsWith(qTok)) {
            for (final id in entry.value) {
              scores[id] = (scores[id] ?? 0.0) + 0.7;
            }
          } else if (IndicPhoneticKey.isNearSoundMatch(qTok, entry.key)) {
            for (final id in entry.value) {
              scores[id] = (scores[id] ?? 0.0) + 0.6;
            }
          }
        }
      }
    }

    if (scores.isEmpty) return const [];
    final ranked = <({Song song, double score})>[];
    for (final entry in scores.entries) {
      final song = _songsById[entry.key];
      if (song == null) continue;
      if (langFilter != null && (song.language ?? '').toLowerCase() != langFilter) {
        continue;
      }
      var score = entry.value / qTokens.length;
      final titleKey = _titleSoundKeys[song.id] ?? '';
      if (titleKey == qKey) {
        score += 2.0;
      } else if (titleKey.startsWith(qKey)) {
        score += 1.0;
      }
      ranked.add((song: song, score: score));
    }

    ranked.sort((a, b) => b.score.compareTo(a.score));
    return ranked.take(limit).map((r) => r.song).toList();
  }

  static void clear() {
    _songsById.clear();
    _byWordKey.clear();
    _titleSoundKeys.clear();
  }
}
