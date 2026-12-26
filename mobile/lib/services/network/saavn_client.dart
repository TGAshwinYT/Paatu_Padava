import 'dart:math' as math;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../domain/models/song.dart';
import 'dynamic_scraper_config_service.dart';
import '../platform/app_logger.dart';
import '../platform/artist_sanitizer.dart';
import '../../data/repositories/song_repository.dart';
import '../../logic/track_quality_filter.dart';

class SaavnClient {
  static final http.Client _client = http.Client();
  static String get baseUrl => DynamicScraperConfigService.saavnBaseUrl;

  static const String allIndianLanguagesCookie =
      'hindi%2Cenglish%2Ctamil%2Ctelugu%2Cpunjabi%2Cmarathi%2Cgujarati%2Cbengali%2Ckannada%2Cbhojpuri%2Cmalayalam%2Curdu%2Charyanvi%2Crajasthani%2Codia%2Cassamese';

  /// Generates dynamic headers with JioSaavn's required regional Cookie.
  /// If language is provided and specific (e.g. 'tamil' or 'hindi'), uses that language.
  /// If language is 'all', 'any', or omitted, uses user's preferred languages or the full multi-language set.
  static Map<String, String> getHeaders([String? language]) {
    String selectedLanguage;
    final lowerLang = language?.toLowerCase().trim();

    if (lowerLang == null || lowerLang.isEmpty || lowerLang == 'all' || lowerLang == 'any') {
      selectedLanguage = allIndianLanguagesCookie;
    } else {
      final parts = lowerLang.split(',').map((l) => Uri.encodeComponent(l.trim())).where((l) => l.isNotEmpty).toList();
      selectedLanguage = parts.join('%2C');
      if (!selectedLanguage.contains('english')) {
        selectedLanguage += '%2Cenglish';
      }
    }

    return {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      'Accept': 'application/json, text/plain, */*',
      'Cookie': 'L=$selectedLanguage; gdpr_acceptance=true',
    };
  }

  static String _extractHighResImage(String? img) {
    if (img == null || img.isEmpty) {
      return '';
    }
    String highRes = img.replaceAll('50x50', '500x500').replaceAll('150x150', '500x500');
    if (highRes.startsWith('http://')) {
      highRes = highRes.replaceFirst('http://', 'https://');
    }
    return highRes;
  }

  static bool isActorOrCast(String name) {
    return !ArtistSanitizer.isGenuineArtist(name);
  }

  static bool isGenuineMusicArtist(Map<dynamic, dynamic> item) {
    return ArtistSanitizer.isGenuineArtist(item);
  }

  static Song _parseSongItem(Map<String, dynamic> item) {
    final more = (item['more_info'] is Map) ? (item['more_info'] as Map) : {};
    final encUrl = (more['encrypted_media_url'] ?? item['encrypted_media_url'])?.toString() ?? '';
    final rawLang = item['language']?.toString() ?? more['language']?.toString();

    // Do NOT treat actors or cast members (e.g. Prakash Raj) as music artists.
    // Check primary_artists, music_directors, or singers roles first.
    String? resolvedArtist;
    String? resolvedArtistId;
    String? resolvedComposer;
    final artistMap = more['artistMap'] ?? item['artistMap'];
    if (artistMap is Map) {
      final primary = artistMap['primary_artists'] as List<dynamic>? ?? [];
      final singers = artistMap['singers'] as List<dynamic>? ?? [];
      final musicDirs = artistMap['music_directors'] as List<dynamic>? ?? [];

      final composerNames = musicDirs
          .map((a) => a['name']?.toString().trim() ?? '')
          .where((n) => n.isNotEmpty && ArtistSanitizer.isGenuineArtist(n))
          .toList();
      if (composerNames.isNotEmpty) {
        resolvedComposer = composerNames.join(', ');
      }

      // Prioritize genuine music directors and playback singers over actors
      final genuineMusicians = [...musicDirs, ...singers].where((a) {
        final n = a['name']?.toString() ?? '';
        return n.isNotEmpty && ArtistSanitizer.isGenuineArtist(n);
      }).toList();

      if (genuineMusicians.isNotEmpty) {
        final seen = <String>{};
        final names = <String>[];
        for (final m in genuineMusicians) {
          final n = m['name']?.toString() ?? '';
          if (n.isNotEmpty && seen.add(n.toLowerCase())) {
            names.add(n);
          }
        }
        resolvedArtist = names.join(', ');
        resolvedArtistId = genuineMusicians.first['id']?.toString();
      } else {
        final validPrimary = primary.where((a) {
          final n = a['name']?.toString() ?? '';
          return n.isNotEmpty && ArtistSanitizer.isGenuineArtist(n);
        }).toList();
        if (validPrimary.isNotEmpty) {
          resolvedArtist = validPrimary.map((a) => a['name']?.toString() ?? '').where((n) => n.isNotEmpty).join(', ');
          resolvedArtistId = validPrimary.first['id']?.toString();
        }
      }
    }

    final musicCandidate = more['music']?.toString() ?? item['music']?.toString() ?? more['singers']?.toString() ?? item['singers']?.toString() ?? item['primary_artists']?.toString();
    if (musicCandidate != null && ArtistSanitizer.isGenuineArtist(musicCandidate)) {
      resolvedArtist ??= musicCandidate;
    }

    if (resolvedArtist == null || resolvedArtist.isEmpty) {
      final subtitle = item['subtitle']?.toString() ?? '';
      if (ArtistSanitizer.isGenuineArtist(subtitle)) {
        resolvedArtist = subtitle;
      }
    }

    final rawMusic = more['music']?.toString() ?? item['music']?.toString();
    if (resolvedComposer == null &&
        rawMusic != null &&
        rawMusic.trim().isNotEmpty &&
        ArtistSanitizer.isGenuineArtist(rawMusic)) {
      resolvedComposer = Song.sanitize(rawMusic);
    }

    return Song(
      id: item['id']?.toString() ?? '',
      title: Song.sanitize(item['song'] ?? item['title'] ?? item['name'], fallback: 'Unknown Title'),
      artist: Song.sanitize(resolvedArtist, fallback: 'Various Artists'),
      album: Song.sanitize(more['album'] ?? item['album'], fallback: 'Unknown Album'),
      albumId: more['album_id']?.toString() ?? item['albumid']?.toString() ?? item['album_id']?.toString(),
      artistId: resolvedArtistId ??
          ((more['artistMap'] is Map &&
                  more['artistMap']['primary_artists'] is List &&
                  (more['artistMap']['primary_artists'] as List).isNotEmpty &&
                  (more['artistMap']['primary_artists'] as List).first is Map)
              ? ((more['artistMap']['primary_artists'] as List).first as Map)['id']?.toString()
              : null) ??
          item['artist_id']?.toString(),
      coverUrl: _extractHighResImage(item['image']?.toString()),
      encryptedMediaUrl: encUrl.isNotEmpty ? encUrl : null,
      duration: int.tryParse((more['duration'] ?? item['duration'])?.toString() ?? '0') ?? 0,
      source: 'saavn',
      language: rawLang?.toLowerCase().trim(),
      composer: resolvedComposer,
      playCount: int.tryParse((more['play_count'] ?? item['play_count'])?.toString() ?? ''),
    );
  }

  /// Direct song details lookup by JioSaavn song ID / PID with decrypted audio URL.
  /// Sub-200ms lookup directly returning studio audio stream without fuzzy search.
  static Future<Song?> getSongDetails(String songId) async {
    final cleanId = songId.trim();
    if (cleanId.isEmpty) return null;
    final uri = Uri.parse(baseUrl).replace(queryParameters: {
      '__call': 'song.getDetails',
      'pids': cleanId,
      '_format': 'json',
      '_marker': '0',
      'ctx': 'android',
    });
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final timeout = attempt == 0
            ? const Duration(milliseconds: 4000)
            : const Duration(milliseconds: 6000);
        final response = await _client.get(uri, headers: getHeaders()).timeout(timeout);
        if (response.statusCode == 200) {
          final data = jsonDecode(response.body);
          if (data is Map && data.containsKey(cleanId)) {
            final item = data[cleanId];
            if (item is Map<String, dynamic>) {
              return _parseSongItem(item);
            } else if (item is Map) {
              return _parseSongItem(Map<String, dynamic>.from(item));
            }
          }
          return null;
        }
      } catch (e) {
        debugPrint('[SaavnClient] getSongDetails attempt ${attempt + 1} notice for $cleanId: $e');
      }
    }
    return null;
  }

  /// Direct client-side autocomplete via JioSaavn autocomplete.get endpoint.
  /// Fetches top query text completions, songs, and albums.
  static Future<Map<String, dynamic>> getAutocompleteData(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return {'completions': <String>[], 'songs': <Song>[], 'albums': <Map<String, dynamic>>[]};

    try {
      final uri = Uri.parse('$baseUrl?__call=autocomplete.get&_format=json&query=${Uri.encodeComponent(clean)}');
      final response = await _client.get(uri, headers: getHeaders()).timeout(const Duration(milliseconds: 2500));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data is Map) {
          final List<String> completions = [];
          final Set<String> seenCompletions = {};
          final List<Song> songs = [];
          final List<Map<String, dynamic>> albums = [];

          void addCompletion(String s) {
            final t = ArtistSanitizer.decodeHtml(s.trim());
            if (t.isNotEmpty && seenCompletions.add(t.toLowerCase())) {
              completions.add(t);
            }
          }

          if (data['topquery'] is Map && data['topquery']['data'] is List) {
            for (final item in data['topquery']['data']) {
              if (item is Map) {
                final title = ArtistSanitizer.decodeHtml((item['title'] ?? item['name'] ?? '').toString());
                if (title.isNotEmpty) addCompletion(title);
                final itemType = (item['type'] ?? '').toString().toLowerCase();
                if (itemType == 'song' && title.isNotEmpty) {
                  final album = ArtistSanitizer.decodeHtml((item['album'] ?? '').toString());
                  var desc = ArtistSanitizer.decodeHtml((item['more_info']?['primary_artists'] ?? item['description'] ?? item['artist'] ?? '').toString());
                  if (album.isNotEmpty && desc.startsWith('$album · ')) {
                    desc = desc.substring('$album · '.length).trim();
                  }
                  var img = (item['image'] ?? '').toString();
                  if (img.contains('50x50')) img = img.replaceAll('50x50', '500x500');
                  if (img.contains('150x150')) img = img.replaceAll('150x150', '500x500');

                  final topSong = Song(
                    id: item['id']?.toString() ?? '',
                    title: title,
                    artist: desc.isNotEmpty ? desc : album,
                    album: album,
                    coverUrl: img,
                    source: 'saavn',
                  );
                  final isDup = songs.any((existing) =>
                      existing.id == topSong.id ||
                      (topSong.canonicalBaseKey.isNotEmpty && existing.canonicalBaseKey == topSong.canonicalBaseKey) ||
                      (topSong.cleanTitleKey.isNotEmpty && existing.cleanTitleKey == topSong.cleanTitleKey));
                  if (!isDup) {
                    songs.insert(0, topSong);
                  }
                } else if (itemType == 'album' && title.isNotEmpty) {
                  final music = ArtistSanitizer.decodeHtml((item['music'] ?? item['description'] ?? item['artist'] ?? '').toString());
                  var img = (item['image'] ?? '').toString();
                  if (img.contains('50x50')) img = img.replaceAll('50x50', '500x500');
                  if (img.contains('150x150')) img = img.replaceAll('150x150', '500x500');

                  final topAlb = {
                    'id': item['id']?.toString() ?? '',
                    'title': title,
                    'artist': music,
                    'image': img,
                    'type': 'Album',
                    'year': (item['more_info'] is Map ? item['more_info']['year'] : null)?.toString(),
                  };
                  if (!albums.any((a) => a['id'] == topAlb['id'])) {
                    albums.insert(0, topAlb);
                  }
                }
              }
            }
          }

          if (data['songs'] is Map && data['songs']['data'] is List) {
            for (final item in data['songs']['data']) {
              if (item is Map) {
                final title = ArtistSanitizer.decodeHtml((item['title'] ?? item['name'] ?? '').toString());
                if (title.isNotEmpty) {
                  addCompletion(title);
                  final album = ArtistSanitizer.decodeHtml((item['album'] ?? '').toString());
                  var desc = ArtistSanitizer.decodeHtml((item['description'] ?? item['artist'] ?? '').toString());
                  if (album.isNotEmpty && desc.startsWith('$album · ')) {
                    desc = desc.substring('$album · '.length).trim();
                  }
                  var img = (item['image'] ?? '').toString();
                  if (img.contains('50x50')) img = img.replaceAll('50x50', '500x500');
                  if (img.contains('150x150')) img = img.replaceAll('150x150', '500x500');

                  final newSong = Song(
                    id: item['id']?.toString() ?? '',
                    title: title,
                    artist: desc.isNotEmpty ? desc : album,
                    album: album,
                    coverUrl: img,
                    source: 'saavn',
                  );
                  final isDup = songs.any((existing) =>
                      existing.id == newSong.id ||
                      (newSong.canonicalBaseKey.isNotEmpty && existing.canonicalBaseKey == newSong.canonicalBaseKey) ||
                      (newSong.cleanTitleKey.isNotEmpty && existing.cleanTitleKey == newSong.cleanTitleKey));
                  if (!isDup) {
                    songs.add(newSong);
                  }
                }
              }
            }
          }

          if (data['albums'] is Map && data['albums']['data'] is List) {
            for (final item in data['albums']['data']) {
              if (item is Map) {
                final title = ArtistSanitizer.decodeHtml((item['title'] ?? item['name'] ?? '').toString());
                if (title.isNotEmpty) {
                  addCompletion(title);
                  final music = ArtistSanitizer.decodeHtml((item['music'] ?? item['description'] ?? item['artist'] ?? '').toString());
                  var img = (item['image'] ?? '').toString();
                  if (img.contains('50x50')) img = img.replaceAll('50x50', '500x500');
                  if (img.contains('150x150')) img = img.replaceAll('150x150', '500x500');

                  albums.add({
                    'id': item['id']?.toString() ?? '',
                    'title': title,
                    'artist': music,
                    'image': img,
                    'type': 'Album',
                    'year': (item['more_info'] is Map ? item['more_info']['year'] : null)?.toString(),
                  });
                }
              }
            }
          }

          if (data['artists'] is Map && data['artists']['data'] is List) {
            for (final item in data['artists']['data']) {
              if (item is Map) {
                final name = ArtistSanitizer.decodeHtml((item['name'] ?? item['title'] ?? '').toString());
                if (name.isNotEmpty) {
                  addCompletion(name);
                }
              }
            }
          }

          return {
            'completions': completions,
            'songs': songs,
            'albums': albums,
          };
        }
      }
    } catch (e) {
      debugPrint('[SaavnClient] getAutocompleteData notice: $e');
    }
    return {'completions': <String>[], 'songs': <Song>[], 'albums': <Map<String, dynamic>>[]};
  }

  /// Direct client-side autocomplete via JioSaavn autocomplete.get endpoint.
  /// Sub-100ms response fetching top query, songs, albums, and artist names.
  static Future<List<String>> getSearchSuggestions(String query) async {
    final data = await getAutocompleteData(query);
    return (data['completions'] as List<dynamic>?)?.cast<String>() ?? <String>[];
  }

  static Future<List<Song>> search(String query, {int limit = 10, int page = 1, String? language}) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];

    try {
      final bool isSpecificLang = language != null &&
          language.isNotEmpty &&
          language.toLowerCase().trim() != 'all' &&
          language.toLowerCase().trim() != 'any';

      final langParam = isSpecificLang
          ? '&languages=${Uri.encodeComponent(language.toLowerCase().trim())}'
          : '';
      final url = '$baseUrl?__call=search.getResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=$limit&p=$page&q=${Uri.encodeComponent(clean)}$langParam';
      final uri = Uri.parse(url);
      final response = await _client.get(uri, headers: getHeaders(language)).timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) return [];

      final dynamic data = (response.body.isNotEmpty) ? json.decode(response.body) : null;
      final results = (data is Map && data['results'] is List)
          ? (data['results'] as List<dynamic>)
          : <dynamic>[];

      final List<Song> songs = [];
      for (final item in results) {
        if (item is Map<String, dynamic>) {
          songs.add(_parseSongItem(item));
        } else if (item is Map) {
          songs.add(_parseSongItem(Map<String, dynamic>.from(item)));
        }
      }

      // If an explicit language filter was specified (e.g. from dedicated language tab/chip), filter by it
      if (isSpecificLang) {
        final targetLang = language.toLowerCase().trim();
        return songs.where((s) => !SongRepository.isLanguageMismatch(s, targetLang)).toList();
      }

      return songs;
    } on SocketException {
      rethrow;
    } on TimeoutException {
      rethrow;
    } on http.ClientException {
      rethrow;
    } catch (e) {
      return [];
    }
  }

  /// Trending songs endpoint with safe null-aware map access and fallback
  static Future<List<Song>> getTrendingSongs({String language = 'Tamil'}) async {
    try {
      final songs = await getTrending(language: language);
      if (songs.isNotEmpty) return songs;
    } catch (e) {
      AppLogger.log('SaavnClient', 'getTrendingSongs error: $e');
    }
    return search('$language Top Hits', language: language);
  }

  static final Map<String, Future<List<Song>>> _inFlightTrending = {};
  static final Map<String, ({List<Song> songs, int tsMs})> _trendingCache = {};

  static Future<List<Song>> getTrending({String language = 'Tamil'}) async {
    final targetLang = language.toLowerCase().trim();
    final cached = _trendingCache[targetLang];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (cached != null && (now - cached.tsMs) < 300000 && cached.songs.isNotEmpty) {
      return cached.songs;
    }
    final inFlight = _inFlightTrending[targetLang];
    if (inFlight != null) return inFlight;

    final future = _fetchTrendingImpl(language, targetLang);
    _inFlightTrending[targetLang] = future;
    try {
      final songs = await future;
      if (songs.isNotEmpty) {
        _trendingCache[targetLang] = (songs: songs, tsMs: DateTime.now().millisecondsSinceEpoch);
      }
      return songs;
    } finally {
      if (identical(_inFlightTrending[targetLang], future)) {
        _inFlightTrending.remove(targetLang);
      }
    }
  }

  static Future<List<Song>> _fetchTrendingImpl(String language, String targetLang) async {
    try {
      final songs = await search('$language Hit Songs', limit: 30, language: language);
      // Strictly filter out tracks where track['language'] != selectedLanguage for regional charts
      final languageFiltered = songs.where((s) {
        if (s.language != null && s.language!.isNotEmpty) {
          return s.language!.toLowerCase().trim() == targetLang;
        }
        return true;
      }).toList();
      final filtered = SongRepository.filterByLanguage(languageFiltered, language);
      if (filtered.isNotEmpty) return filtered;
      if (languageFiltered.isNotEmpty) return languageFiltered;
    } catch (e) {
      AppLogger.log('SaavnClient', 'getTrending error: $e');
    }
    return search('$language Top Hits', language: language);
  }

  /// Direct on-device artist avatar lookup via JioSaavn
  static Future<String?> getArtistImage(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) return null;
    try {
      final url = 'https://www.jiosaavn.com/api.php?__call=search.getArtistResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=2&p=1&q=${Uri.encodeComponent(clean)}';
      final response = await _client.get(Uri.parse(url), headers: getHeaders()).timeout(const Duration(seconds: 3));

      if (response.statusCode != 200) return null;
      final data = json.decode(response.body);
      if (data is Map && data['results'] is List && (data['results'] as List).isNotEmpty) {
        final first = (data['results'] as List).first;
        if (first is Map && first['image'] != null) {
          final rawImg = first['image'].toString();
          return _extractHighResImage(rawImg);
        }
      }
    } catch (e) {
      AppLogger.debug('SaavnClient', 'Handled exception: $e');
    }
    return null;
  }

  static Future<List<Map<String, dynamic>>> searchAlbums(String query, {int limit = 15, String? language}) async {
    try {
      final bool isSpecificLang = language != null &&
          language.isNotEmpty &&
          language.toLowerCase().trim() != 'all' &&
          language.toLowerCase().trim() != 'any';

      // Fetch larger batch (at least 35) because JioSaavn indexes promotional single releases first,
      // while full multi-track soundtrack albums are placed at indices 20-30.
      final fetchCount = math.max(limit * 2, 35);

      final uri = Uri.parse(baseUrl).replace(queryParameters: {
        '__call': 'search.getAlbumResults',
        '_format': 'json',
        '_marker': '0',
        'api_version': '4',
        'ctx': 'web6dot0',
        'p': '1',
        'n': fetchCount.toString(),
        'q': query.trim(),
        if (isSpecificLang) 'languages': language.toLowerCase().trim(),
      });

      final response = await _client.get(uri, headers: getHeaders(language)).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return [];

      final data = json.decode(response.body);
      final results = data['results'] as List<dynamic>? ?? [];
      final List<Map<String, dynamic>> multiSongAlbums = [];
      final List<Map<String, dynamic>> otherAlbums = [];

      for (final item in results) {
        if (item is! Map) continue;
        final more = item['more_info'] ?? {};
        final songCount = int.tryParse(more['song_count']?.toString() ?? '0') ??
            int.tryParse(item['song_count']?.toString() ?? '0') ?? 0;
        final rawTitle = (item['title'] ?? '').toString();
        final title = rawTitle.toLowerCase();
        final albLang = (item['language']?.toString() ?? more['language']?.toString() ?? '').toLowerCase().trim();

        // Purge non-Indian foreign language albums (Arabic, Persian, etc.) unless explicitly queried
        const nonRegionalLanguages = {
          'arabic', 'spanish', 'french', 'turkish', 'russian', 'korean', 'chinese', 'german', 'italian', 'persian', 'japanese'
        };
        if (albLang.isNotEmpty && nonRegionalLanguages.contains(albLang)) {
          if (!query.toLowerCase().contains(albLang)) {
            continue;
          }
        }

        // When a specific language was requested (e.g. from language tab), apply language match
        if (isSpecificLang) {
          final targetLang = language.toLowerCase().trim();
          final dummySong = Song(
            id: item['id']?.toString() ?? '',
            title: title,
            artist: Song.sanitize(more['music'] ?? item['subtitle'] ?? ''),
            album: title,
            coverUrl: '',
            language: albLang,
          );
          if (SongRepository.isLanguageMismatch(dummySong, targetLang)) {
            continue;
          }
        }

        final rawArtistStr = Song.sanitize(more['music'] ?? item['subtitle'] ?? '', fallback: 'Various Artists');
        final genuineArtists = ArtistSanitizer.extractAllGenuineArtists(rawArtistStr);
        if (rawArtistStr.isNotEmpty &&
            rawArtistStr != 'Various Artists' &&
            !rawArtistStr.toLowerCase().contains('various') &&
            genuineArtists.isEmpty &&
            !ArtistSanitizer.isGenuineArtist(rawArtistStr)) {
          continue;
        }
        final artistName = genuineArtists.isNotEmpty ? genuineArtists.join(', ') : rawArtistStr;

        final albumEntry = {
          'id': item['id']?.toString() ?? '',
          'title': Song.sanitize(item['title'], fallback: 'Unknown Album'),
          'artist': artistName,
          'image': _extractHighResImage(item['image']?.toString()),
          'year': item['year']?.toString() ?? more['year']?.toString() ?? '',
          'song_count': songCount,
          'language': item['language']?.toString() ?? more['language']?.toString() ?? '',
        };

        if (songCount > 1) {
          multiSongAlbums.add(albumEntry);
        } else if (!title.contains('single') && !title.contains('teaser') && !title.contains('trailer')) {
          otherAlbums.add(albumEntry);
        }
      }

      // Prioritize full multi-track albums first, then relevant promotional releases as fallback
      final validAlbums = [...multiSongAlbums, ...otherAlbums];
      return validAlbums.take(limit).toList();
    } catch (e) {
      return [];
    }
  }

  static Future<List<Map<String, dynamic>>> searchArtists(String query, {int limit = 15, String? language}) async {
    try {
      final uri = Uri.parse(baseUrl).replace(queryParameters: {
        '__call': 'search.getArtistResults',
        '_format': 'json',
        '_marker': '0',
        'api_version': '4',
        'ctx': 'web6dot0',
        'p': '1',
        'n': limit.toString(),
        'q': query.trim(),
        if (language != null && language.isNotEmpty) 'languages': language.toLowerCase().trim(),
      });

      final response = await _client.get(uri, headers: getHeaders(language)).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return [];

      final data = json.decode(response.body);
      final results = data['results'] as List<dynamic>? ?? [];

      final seenNames = <String>{};
      final validArtists = <Map<String, dynamic>>[];
      for (final item in results) {
        if (item is Map) {
          final rawName = Song.sanitize(item['name'] ?? item['title'] ?? '').trim();
          if (rawName.isEmpty || rawName.toLowerCase() == 'unknown artist') continue;
          if (ArtistSanitizer.isCompositeOrMultiArtist(rawName)) continue;
          if (!isGenuineMusicArtist(item)) continue;

          final canon = ArtistSanitizer.canonicalArtistName(rawName).toLowerCase();
          if (seenNames.add(canon)) {
            validArtists.add({
              'id': item['id']?.toString() ?? '',
              'name': ArtistSanitizer.canonicalArtistName(rawName),
              'image': _extractHighResImage(item['image']?.toString()),
              'role': item['role']?.toString() ?? item['extra']?.toString() ?? 'Artist',
            });
          }
        }
      }

      return validArtists;
    } catch (e) {
      return [];
    }
  }

  static Future<List<Map<String, dynamic>>> searchPlaylists(
    String query, {
    int limit = 15,
    String? language,
  }) async {
    try {
      final bool isSpecificLang = language != null &&
          language.isNotEmpty &&
          language.toLowerCase().trim() != 'all' &&
          language.toLowerCase().trim() != 'any';

      final uri = Uri.parse(baseUrl).replace(queryParameters: {
        '__call': 'search.getPlaylistResults',
        '_format': 'json',
        '_marker': '0',
        'api_version': '4',
        'ctx': 'web6dot0',
        'p': '1',
        'n': limit.toString(),
        'q': query.trim(),
        if (isSpecificLang) 'languages': language.toLowerCase().trim(),
      });

      final response = await _client.get(uri, headers: getHeaders(language)).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return [];

      final data = json.decode(response.body);
      final results = data['results'] as List<dynamic>? ?? [];
      final validPlaylists = <Map<String, dynamic>>[];

      for (final item in results) {
        if (item is! Map) continue;
        final more = item['more_info'] ?? {};
        final songCount = int.tryParse(more['song_count']?.toString() ?? '') ??
            int.tryParse(item['song_count']?.toString() ?? '') ?? 0;
        final title = Song.sanitize(item['title'] ?? item['name'], fallback: 'Playlist');
        final subtitle = item['subtitle']?.toString().isNotEmpty == true
            ? item['subtitle'].toString()
            : (songCount > 0 ? '$songCount Songs' : 'JioSaavn Playlist');

        validPlaylists.add({
          'id': item['id']?.toString() ?? '',
          'title': title,
          'subtitle': subtitle,
          'image': _extractHighResImage(item['image']?.toString()),
          'song_count': songCount,
          'source': 'saavn',
          'type': 'playlist',
        });
      }

      return validPlaylists;
    } catch (e) {
      return [];
    }
  }

  static Future<Map<String, dynamic>?> getPlaylistDetails(String playlistId) async {
    if (playlistId.trim().isEmpty) return null;
    try {
      final uri = Uri.parse(baseUrl).replace(queryParameters: {
        '__call': 'playlist.getDetails',
        '_format': 'json',
        '_marker': '0',
        'api_version': '4',
        'ctx': 'web6dot0',
        'listid': playlistId.trim(),
      });

      final response = await _client.get(uri, headers: getHeaders()).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return null;

      final data = json.decode(response.body);
      final playlistImage = _extractHighResImage(data['image']?.toString());
      final list = data['list'] as List<dynamic>? ?? data['songs'] as List<dynamic>? ?? [];
      final List<Song> songs = [];

      for (final item in list) {
        if (item is! Map) continue;
        final parsed = _parseSongItem(Map<String, dynamic>.from(item));
        if (TrackQualityFilter.shouldKeep(title: parsed.title, durationSec: parsed.duration)) {
          if (parsed.coverUrl.isEmpty && playlistImage.isNotEmpty) {
            songs.add(parsed.copyWith(coverUrl: playlistImage));
          } else {
            songs.add(parsed);
          }
        }
      }

      return {
        'id': data['id']?.toString() ?? playlistId,
        'title': Song.sanitize(data['title'] ?? data['name'], fallback: 'JioSaavn Playlist'),
        'subtitle': data['subtitle']?.toString() ?? '${songs.length} Songs',
        'image': playlistImage,
        'songs': songs,
        'source': 'saavn',
      };
    } catch (e) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> getAlbumDetails(String albumId) async {
    try {
      final uri = Uri.parse(baseUrl).replace(queryParameters: {
        '__call': 'content.getAlbumDetails',
        '_format': 'json',
        '_marker': '0',
        'api_version': '4',
        'ctx': 'web6dot0',
        'albumid': albumId,
      });

      final response = await _client.get(uri, headers: getHeaders()).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return null;

      final data = json.decode(response.body);
      final albumTitle = Song.sanitize(data['title'] ?? data['name'], fallback: 'Unknown Album');
      final albumImage = _extractHighResImage(data['image']?.toString());
      final albumLang = data['language']?.toString() ?? '';
      final resolvedAlbumId = data['id']?.toString() ?? data['albumid']?.toString() ?? albumId;
      final list = (data['songs'] as List<dynamic>?) ?? (data['list'] as List<dynamic>?) ?? [];
      final List<Song> songs = [];
      for (final item in list) {
        if (item is! Map) continue;
        final parsed = _parseSongItem(Map<String, dynamic>.from(item));
        final enriched = parsed.copyWith(
          album: (parsed.album.isEmpty || parsed.album == 'Unknown Album') ? albumTitle : parsed.album,
          albumId: (parsed.albumId == null || parsed.albumId!.isEmpty) ? resolvedAlbumId : parsed.albumId,
          coverUrl: (parsed.coverUrl.isEmpty && albumImage.isNotEmpty) ? albumImage : parsed.coverUrl,
          language: (parsed.language == null || parsed.language!.isEmpty) ? albumLang : parsed.language,
        );
        songs.add(enriched);
      }

      return {
        'id': data['id']?.toString() ?? data['albumid']?.toString() ?? albumId,
        'title': Song.sanitize(data['title'] ?? data['name'], fallback: 'Unknown Album'),
        'artist': Song.sanitize(data['primary_artists'], fallback: 'Various Artists'),
        'image': albumImage,
        'year': data['year']?.toString() ?? '',
        'songs': songs,
      };
    } catch (e) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> getArtistDetails(String artistId) async {
    if (artistId.trim().isEmpty) return null;
    try {
      final uri = Uri.parse(baseUrl).replace(queryParameters: {
        '__call': 'artist.getArtistPageDetails',
        '_format': 'json',
        '_marker': '0',
        'api_version': '4',
        'ctx': 'web6dot0',
        'artistId': artistId,
        'n_song': '50',
        'n_album': '20',
      });

      final response = await _client.get(uri, headers: getHeaders()).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return null;

      final data = json.decode(response.body);
      final topSongs = data['topSongs'] as List<dynamic>? ?? [];
      final moreSongs = (data['songs'] is List) ? (data['songs'] as List<dynamic>) : [];
      final combined = [...topSongs, ...moreSongs];
      final List<Song> songs = [];
      for (final item in combined) {
        if (item is Map) {
          songs.add(_parseSongItem(Map<String, dynamic>.from(item)));
        }
      }

      return {
        'id': data['artistId']?.toString() ?? artistId,
        'name': Song.sanitize(data['name'], fallback: 'Artist'),
        'image': _extractHighResImage(data['image']?.toString()),
        'songs': songs,
      };
    } catch (e) {
      return null;
    }
  }

  /// Fetches albums in an artist's discography directly with verified artwork
  static Future<List<Map<String, dynamic>>> getArtistAlbums(String artistId, {int limit = 50}) async {
    if (artistId.trim().isEmpty) return const [];
    try {
      final uri = Uri.parse(baseUrl).replace(queryParameters: {
        '__call': 'artist.getArtistPageDetails',
        '_format': 'json',
        '_marker': '0',
        'api_version': '4',
        'ctx': 'web6dot0',
        'artistId': artistId,
        'n_song': '10',
        'n_album': limit.toString(),
      });

      final response = await _client.get(uri, headers: getHeaders()).timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) return const [];

      var body = response.body.trim();
      if (body.contains('{')) {
        body = body.substring(body.indexOf('{'));
        if (body.endsWith(')')) body = body.substring(0, body.length - 1);
      }
      final data = json.decode(body);
      final rawAlbs = (data['topAlbums'] ?? data['albums']) as List<dynamic>? ?? [];
      final List<Map<String, dynamic>> albums = [];
      final artistName = Song.sanitize(data['name'], fallback: 'Artist');

      for (final a in rawAlbs) {
        if (a is Map) {
          final id = a['id']?.toString() ?? '';
          final title = (a['title'] ?? a['name'] ?? '').toString();
          if (id.isNotEmpty && title.isNotEmpty) {
            albums.add({
              'id': id,
              'title': Song.sanitize(title),
              'artist': artistName,
              'image': _extractHighResImage(a['image']?.toString()),
              'year': a['year']?.toString() ?? '',
              'song_count': a['more_info']?['song_count'] ?? a['song_count'] ?? 0,
              'source': 'saavn',
            });
          }
        }
      }
      return albums;
    } catch (_) {
      return const [];
    }
  }

  /// Fetches extensive songs for an artist across top hits and catalog
  static Future<List<Song>> getArtistSongs(String artistName, {int limit = 50}) async {
    final clean = artistName.trim();
    if (clean.isEmpty) return [];
    try {
      final hits = await search('$clean Hit Songs', limit: (limit / 2).ceil());
      final catalog = await search(clean, limit: (limit / 2).ceil());
      return [...hits, ...catalog];
    } catch (_) {
      return [];
    }
  }

  /// Fetch related recommendation tracks from JioSaavn (`reco.getreco`)
  static Future<List<Song>> getRelatedSongs(String songId, {String? language}) async {
    try {
      final uri = Uri.parse(baseUrl).replace(queryParameters: {
        '__call': 'reco.getreco',
        '_format': 'json',
        '_marker': '0',
        'api_version': '4',
        'ctx': 'web6dot0',
        'pid': songId,
        if (language != null && language.isNotEmpty) 'language': language.toLowerCase(),
      });

      final response = await _client.get(uri, headers: getHeaders(language)).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return [];

      final dynamic data = (response.body.isNotEmpty) ? json.decode(response.body) : null;
      final list = (data is List)
          ? data
          : (data is Map ? (data['songs'] ?? data['data'] ?? []) : []);
      final List<Song> songs = [];
      for (final item in list) {
        if (item is Map) {
          songs.add(_parseSongItem(Map<String, dynamic>.from(item)));
        }
      }

      // If an explicit language was targeted, filter out direct mismatches, otherwise return all related tracks
      if (language != null && language.isNotEmpty && language.toLowerCase().trim() != 'all' && language.toLowerCase().trim() != 'any') {
        final targetLang = language.toLowerCase().trim();
        return songs.where((s) => !SongRepository.isLanguageMismatch(s, targetLang)).toList();
      }

      return songs;
    } catch (e) {
      AppLogger.log('SaavnClient', 'getRelatedSongs error: $e');
      return [];
    }
  }
}
