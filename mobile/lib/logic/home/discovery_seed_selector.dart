import '../../domain/models/song.dart';

/// A curated seed card for the "Find your next favourite song" discovery shelf.
class DiscoverySeedItem {
  final Song song;
  final String reasonLabel;
  final String cleanTitle;
  final String subtitle;

  const DiscoverySeedItem({
    required this.song,
    required this.reasonLabel,
    required this.cleanTitle,
    required this.subtitle,
  });
}

/// Selects diverse, personalized discovery seeds across Favorites, Recent History,
/// Onboarding Favorite Artists, and Trending/Made-For-You pools.
///
/// Guarantees at most 1 track per film/album and prioritizes 1 track per artist
/// with multi-language round-robin parity.
class DiscoverySeedSelector {
  static final RegExp _fromParensRegex = RegExp(
    r'''\s*[(\[]\s*from\s+["']?[^)\]]+["']?\s*[)\]]''',
    caseSensitive: false,
  );
  static final RegExp _extractFromFilmRegex = RegExp(
    r'''[(\[]\s*from\s+["']?([^)"\]]+)["']?\s*[)\]]''',
    caseSensitive: false,
  );
  static final RegExp _collabSplitRegex = RegExp(
    r'[,&]|\b(?:feat|ft)\b\.?',
    caseSensitive: false,
  );
  static final RegExp _albumNoiseRegex = RegExp(
    r'\b(original motion picture soundtrack|soundtrack|ost|deluxe edition|motion picture)\b',
    caseSensitive: false,
  );

  static const Set<String> _genericAlbums = {
    '',
    'youtube music',
    'youtube playlist',
    'unknown album',
    'unknown',
    'single',
  };

  /// Strips `(From "Film Name")` and trailing pipe metadata for clean card titles.
  static String cleanDisplayTitle(String rawTitle) {
    var cleaned = Song.sanitize(rawTitle)
        .replaceAll(_fromParensRegex, '')
        .split('|')
        .first
        .trim();
    return cleaned.isNotEmpty ? cleaned : Song.sanitize(rawTitle).trim();
  }

  /// Extracts a normalized film/album key so multiple tracks from the same movie
  /// collapse into a single discovery card.
  static String normalizeFilmKey(Song song) {
    final fromMatch = _extractFromFilmRegex.firstMatch(song.title);
    final rawAlbum = song.album.trim();
    final chosen = (fromMatch != null && (fromMatch.group(1)?.trim().isNotEmpty ?? false))
        ? fromMatch.group(1)!.trim()
        : (_genericAlbums.contains(rawAlbum.toLowerCase()) ? cleanDisplayTitle(song.title) : rawAlbum);

    return chosen
        .toLowerCase()
        .replaceAll(_albumNoiseRegex, ' ')
        .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _normalizeArtistKey(String artist) {
    return artist
        .split(_collabSplitRegex)
        .first
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _buildSubtitle(Song song) {
    final artist = Song.sanitize(song.artist)
        .split(_collabSplitRegex)
        .first
        .trim();
    final album = song.album.trim();
    final hasRealAlbum = album.isNotEmpty &&
        !_genericAlbums.contains(album.toLowerCase()) &&
        album.toLowerCase() != cleanDisplayTitle(song.title).toLowerCase();
    if (artist.isNotEmpty && hasRealAlbum) {
      return '$artist • $album';
    }
    return artist.isNotEmpty ? artist : (hasRealAlbum ? album : 'Music Radio');
  }

  static List<Song> _orderPoolByLanguageBalance(
    List<Song> pool,
    List<String> preferredLanguages,
    Map<String, int> langCounts,
  ) {
    if (pool.length <= 1 || preferredLanguages.length <= 1) return pool;
    final langs = preferredLanguages
        .map((l) => l.trim().toLowerCase())
        .where((l) => l.isNotEmpty)
        .toList();
    if (langs.length <= 1) return pool;

    final buckets = <String, List<Song>>{for (final l in langs) l: <Song>[]};
    final other = <Song>[];
    for (final s in pool) {
      final lang = (s.language ?? '').trim().toLowerCase();
      if (buckets.containsKey(lang)) {
        buckets[lang]!.add(s);
      } else {
        other.add(s);
      }
    }

    // Simulate greedy least-represented language selection so earlier stages'
    // counts carry over into subsequent pools.
    final simCounts = <String, int>{
      for (final l in langs) l: langCounts[l] ?? 0,
    };
    final cursors = <String, int>{for (final l in langs) l: 0};
    final result = <Song>[];

    while (true) {
      String? bestLang;
      int bestCount = 1 << 30;
      for (final l in langs) {
        final idx = cursors[l]!;
        if (idx < buckets[l]!.length && simCounts[l]! < bestCount) {
          bestCount = simCounts[l]!;
          bestLang = l;
        }
      }
      if (bestLang == null) break;
      result.add(buckets[bestLang]![cursors[bestLang]!]);
      cursors[bestLang] = cursors[bestLang]! + 1;
      simCounts[bestLang] = simCounts[bestLang]! + 1;
    }

    result.addAll(other);
    return result;
  }

  static List<DiscoverySeedItem> selectSeeds({
    List<Song> favorites = const [],
    List<Song> recentHistory = const [],
    List<Song> madeForYou = const [],
    List<Song> trendingMerged = const [],
    List<Song> newReleases = const [],
    List<String> favoriteArtists = const [],
    List<String> preferredLanguages = const [],
    int limit = 8,
  }) {
    if (limit <= 0) return const [];

    final selected = <DiscoverySeedItem>[];
    final seenIds = <String>{};
    final seenTitleKeys = <String>{};
    final seenFilmKeys = <String>{};
    final seenCovers = <String>{};
    final artistCounts = <String, int>{};
    final langCounts = <String, int>{};

    bool tryAdd(Song song, String reasonLabel, {int maxPerArtist = 1}) {
      if (selected.length >= limit) return false;
      if (song.id.isEmpty || seenIds.contains(song.id)) return false;

      final titleKey = song.canonicalBaseKey;
      if (titleKey.isNotEmpty && seenTitleKeys.contains(titleKey)) return false;

      final filmKey = normalizeFilmKey(song);
      if (filmKey.isNotEmpty && seenFilmKeys.contains(filmKey)) return false;

      final cover = song.coverUrl.trim();
      if (cover.isNotEmpty && seenCovers.contains(cover)) return false;

      final artistKey = _normalizeArtistKey(song.artist);
      if (artistKey.isNotEmpty && (artistCounts[artistKey] ?? 0) >= maxPerArtist) {
        return false;
      }

      seenIds.add(song.id);
      if (titleKey.isNotEmpty) seenTitleKeys.add(titleKey);
      if (filmKey.isNotEmpty) seenFilmKeys.add(filmKey);
      if (cover.isNotEmpty) seenCovers.add(cover);
      if (artistKey.isNotEmpty) {
        artistCounts[artistKey] = (artistCounts[artistKey] ?? 0) + 1;
      }
      final langKey = (song.language ?? '').trim().toLowerCase();
      if (langKey.isNotEmpty) {
        langCounts[langKey] = (langCounts[langKey] ?? 0) + 1;
      }

      selected.add(DiscoverySeedItem(
        song: song,
        reasonLabel: reasonLabel,
        cleanTitle: cleanDisplayTitle(song.title),
        subtitle: _buildSubtitle(song),
      ));
      return true;
    }

    int addFromPool(List<Song> pool, String reasonLabel, int maxCount, {int maxPerArtist = 1}) {
      var added = 0;
      for (final song in _orderPoolByLanguageBalance(pool, preferredLanguages, langCounts)) {
        if (added >= maxCount || selected.length >= limit) break;
        if (tryAdd(song, reasonLabel, maxPerArtist: maxPerArtist)) {
          added++;
        }
      }
      return added;
    }

    // 1. Up to 2 from liked Favorites
    addFromPool(favorites, 'Because you liked', 2);

    // 2. Up to 2 from Recent History
    addFromPool(recentHistory, 'Recently played', 2);

    // 3. Up to 2 matching onboarding Favorite Artists from fresh discovery pools
    final favArtistKeys = favoriteArtists
        .map(_normalizeArtistKey)
        .where((k) => k.isNotEmpty)
        .toSet();
    final discoveryPool = <Song>[...madeForYou, ...trendingMerged, ...newReleases];
    if (favArtistKeys.isNotEmpty) {
      final knownKeys = <String>{
        ...favorites.map((s) => s.canonicalBaseKey),
        ...recentHistory.map((s) => s.canonicalBaseKey),
      };
      final artistMatched = discoveryPool.where((s) {
        if (knownKeys.contains(s.canonicalBaseKey)) return false;
        final ak = _normalizeArtistKey(s.artist);
        return ak.isNotEmpty &&
            favArtistKeys.any((fav) => ak.contains(fav) || fav.contains(ak));
      }).toList();
      addFromPool(artistMatched, 'Your artist', 2);
    }

    // 4. Fill remaining slots from diverse fresh discovery tracks
    addFromPool(discoveryPool, 'Discover', limit - selected.length);

    // 5. Fallback if still under limit: relax artist cap (still 1 per film/album)
    if (selected.length < limit) {
      addFromPool(discoveryPool, 'Discover', limit - selected.length, maxPerArtist: 2);
      addFromPool(favorites, 'Because you liked', limit - selected.length, maxPerArtist: 2);
      addFromPool(recentHistory, 'Recently played', limit - selected.length, maxPerArtist: 2);
    }

    return selected;
  }
}
