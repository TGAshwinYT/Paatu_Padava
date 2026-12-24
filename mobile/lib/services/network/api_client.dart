import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../domain/models/song.dart';
import '../auth/auth_manager.dart';
import '../storage/settings_manager.dart';
import '../youtube_client.dart';
import 'saavn_client.dart';
import 'recommendation_circuit_breaker.dart';
import 'unified_http_client.dart';
import '../spotify/spotify_import_service.dart';
import '../audio/queue_cooldown_manager.dart';
import '../../core/app_config.dart';
import '../platform/app_logger.dart';
import '../../data/repositories/song_repository.dart';

class SearchResultBundle {
  final Map<String, dynamic>? topResult;
  final List<Song> songs;
  final List<Map<String, dynamic>> artists;
  final List<Map<String, dynamic>> albums;
  final String? didYouMean;

  SearchResultBundle({
    this.topResult,
    required this.songs,
    required this.artists,
    required this.albums,
    this.didYouMean,
  });
}

class RateLimitNotice {
  final int seq;
  final String message;
  const RateLimitNotice(this.seq, this.message);
}

class ApiClient {
  static int _rateLimitSeq = 0;
  static final ValueNotifier<RateLimitNotice?> rateLimitNotice =
      ValueNotifier<RateLimitNotice?>(null);

  static int _parseRetryAfterSeconds(http.Response response, {int fallback = 2}) {
    final raw = response.headers['retry-after'] ?? response.headers['Retry-After'];
    final parsed = int.tryParse(raw?.trim() ?? '');
    if (parsed == null || parsed <= 0) return fallback;
    return parsed > 60 ? 60 : parsed;
  }

  static void _notifyRateLimit(int retryAfterSeconds) {
    final msg = 'Too many requests. Please wait ${retryAfterSeconds}s and try again.';
    rateLimitNotice.value = RateLimitNotice(++_rateLimitSeq, msg);
    AppLogger.log('ApiClient', 'HTTP 429 rate-limited (Retry-After: ${retryAfterSeconds}s)');
  }

  static String get baseUrl => AppConfig.backendUrl;

  static Map<String, String> get _headers {
    final map = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    final token = AuthManager.token;
    if (token != null && token.isNotEmpty) {
      map['Authorization'] = 'Bearer $token';
    }
    return map;
  }

  // ================= 1. Machine Learning & Listen History ================= //

  static Future<void> recordSearchClick(Song song, {String? query}) async {
    try {
      final uri = Uri.parse('$baseUrl/api/history/search-click');
      final body = json.encode({
        'id': song.id,
        'title': song.title,
        'artist': song.artist,
        'cover_url': song.coverUrl,
        'audio_url': song.streamUrl ?? '',
        'language': song.language ?? '',
        if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
      });

      await UnifiedHttpClient.post(uri, headers: _headers, body: body, timeout: const Duration(seconds: 4));
    } catch (e) {
      debugPrint('[ApiClient] recordSearchClick notice: $e');
    }
  }

  static Future<void> addListenHistory(Song song) async {
    try {
      final uri = Uri.parse('$baseUrl/api/history/listen');
      final body = json.encode({
        'id': song.id,
        'title': song.title,
        'artist': song.artist,
        'cover_url': song.coverUrl,
        'audio_url': song.streamUrl ?? '',
        'language': song.language ?? '',
      });

      await UnifiedHttpClient.post(uri, headers: _headers, body: body, timeout: const Duration(seconds: 4));
    } catch (e) {
      debugPrint('[ApiClient] addListenHistory notice: $e');
    }
  }

  static Future<List<Song>> fetchListenHistory() async {
    try {
      final uri = Uri.parse('$baseUrl/api/history/listen');
      final response = await UnifiedHttpClient.get(uri, headers: _headers, timeout: const Duration(seconds: 6));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data is List) {
          final List<Song> list = [];
          for (final item in data) {
            if (item is Map) {
              list.add(Song(
                id: item['yt_video_id']?.toString() ?? item['id']?.toString() ?? '',
                title: Song.sanitize(item['title'], fallback: 'Track'),
                artist: Song.sanitize(item['artist'], fallback: 'Artist'),
                album: '',
                duration: 0,
                coverUrl: item['cover_url']?.toString() ?? '',
                streamUrl: item['audio_url']?.toString(),
                source: 'history',
                language: item['language']?.toString(),
              ));
            }
          }
          return list;
        }
      }
    } catch (e) {
      debugPrint('[ApiClient] fetchListenHistory notice: $e');
    }
    return [];
  }

  static Future<List<Song>> fetchForYou({String? language}) async {
    final targetLang = (language != null && language.isNotEmpty && language.toLowerCase() != 'all') ? language.toLowerCase() : null;
    try {
      final uri = Uri.parse('$baseUrl/api/music/for-you').replace(queryParameters: {
        'language': targetLang,
      });
      final response = await UnifiedHttpClient.get(uri, headers: _headers, timeout: const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final queue = data['queue'] as List<dynamic>? ?? [];
        final mapped = _mapSongs(queue);

        // Strict post-fetch filtering: prevent injecting random foreign tracks when language preference is set
        final prefLangs = SettingsManager.preferredLanguages.map((l) => l.toLowerCase()).toSet();
        if (prefLangs.isNotEmpty) {
          final strictlyFiltered = mapped.where((s) {
            if (s.language == null || s.language!.isEmpty) return true;
            return prefLangs.contains(s.language!.toLowerCase());
          }).toList();
          return strictlyFiltered.isNotEmpty ? strictlyFiltered : mapped;
        }
        return mapped;
      }
    } catch (e) {
      debugPrint('[ApiClient] fetchForYou notice: $e');
    }
    return [];
  }

  static final RecommendationCircuitBreaker _recBreaker = RecommendationCircuitBreaker();

  @visibleForTesting
  static void resetRecommendationBreaker() => _recBreaker.reset();

  @visibleForTesting
  static bool isRecommendationBreakerOpen({DateTime? now}) =>
      _recBreaker.isOpen(now: now);

  static Future<List<Song>> fetchRecommendations(
    String songId, {
    String? artist,
    String? language,
    int limit = 25,
    Duration timeout = const Duration(seconds: 3),
    Future<http.Response> Function(Uri uri, Map<String, String> headers, Duration timeout)? httpGetOverride,
  }) async {
    final gate = _recBreaker.tryAcquire();
    if (!gate.allowed) return [];

    final hasExplicitLang = language != null && language.trim().isNotEmpty;
    final targetLang = hasExplicitLang
        ? language.trim()
        : (SettingsManager.preferredLanguages.isNotEmpty
            ? SettingsManager.preferredLanguages.join(',')
            : 'Tamil');
    try {
      final uri = Uri.parse('$baseUrl/api/music/recommendations/$songId').replace(queryParameters: {
        if (artist != null && artist.isNotEmpty) 'artist': artist,
        'lang': targetLang.toLowerCase(),
        'language': targetLang,
        'limit': limit.clamp(1, 50).toString(),
      });

      final response = await (httpGetOverride != null
          ? httpGetOverride(uri, _headers, timeout)
          : UnifiedHttpClient.get(uri, headers: _headers, timeout: timeout));
      if (response.statusCode == 200) {
        _recBreaker.recordSuccess();
        final data = json.decode(response.body);
        final list = (data is List) ? data : (data['recommendations'] ?? data['data'] ?? []);
        if (list is List) {
          final mapped = _mapSongs(list);
          final filterLangs = hasExplicitLang
              ? targetLang.split(',').map((l) => l.trim().toLowerCase()).where((l) => l.isNotEmpty).toSet()
              : SettingsManager.preferredLanguages.map((l) => l.toLowerCase()).toSet();
          if (filterLangs.isNotEmpty) {
            final strictlyFiltered = mapped.where((s) {
              if (s.language == null || s.language!.isEmpty) return true;
              return filterLangs.contains(s.language!.toLowerCase());
            }).toList();
            return strictlyFiltered.isNotEmpty ? strictlyFiltered : mapped;
          }
          return mapped;
        }
        return [];
      }

      if (response.statusCode >= 500) {
        _recBreaker.recordFailure();
      }
    } on TimeoutException catch (e) {
      _recBreaker.recordFailure();
      debugPrint('[ApiClient] fetchRecommendations timeout: $e');
    } catch (e) {
      _recBreaker.recordFailure();
      debugPrint('[ApiClient] fetchRecommendations notice: $e');
    } finally {
      _recBreaker.releaseProbe(gate.isHalfOpenProbe);
    }
    return [];
  }

  // ================= 2. Spotify-Grade Search Engine ================= //

  static Future<SearchResultBundle?> searchGlobal(String query, {String? language}) async {
    final clean = query.trim();
    if (clean.isEmpty) return null;

    final targetLang = (language != null && language.isNotEmpty && language.toLowerCase() != 'all') ? language.toLowerCase() : null;

    try {
      final uri = Uri.parse('$baseUrl/api/music/search').replace(queryParameters: {
        'query': clean,
        'language': targetLang,
      });
      var response = await UnifiedHttpClient.get(uri, headers: _headers, timeout: const Duration(seconds: 8));
      if (response.statusCode == 429) {
        final retryAfter = _parseRetryAfterSeconds(response);
        _notifyRateLimit(retryAfter);
        if (retryAfter <= 3) {
          await Future.delayed(Duration(seconds: retryAfter));
          response = await UnifiedHttpClient.get(uri, headers: _headers, timeout: const Duration(seconds: 8));
        }
      }

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final matches = data['global_matches'] as Map<String, dynamic>? ?? {};

        final topResult = matches['top_result'] as Map<String, dynamic>?;
        final rawSongs = matches['songs'] as List<dynamic>? ?? [];
        final rawArtists = matches['artists'] as List<dynamic>? ?? [];
        final rawAlbums = matches['albums'] as List<dynamic>? ?? [];
        final didYouMean = matches['did_you_mean']?.toString();

        return SearchResultBundle(
          topResult: topResult != null
              ? {
                  ...topResult,
                  'title': Song.sanitize(topResult['title']),
                  'artist': Song.sanitize(topResult['artist']),
                }
              : null,
          songs: _mapSongs(rawSongs),
          artists: rawArtists.map((e) => Map<String, dynamic>.from(e as Map).map(
                (k, v) => MapEntry(k, (k == 'name' || k == 'title') ? Song.sanitize(v) : v),
              )).toList(),
          albums: rawAlbums.map((e) => Map<String, dynamic>.from(e as Map).map(
                (k, v) => MapEntry(k, (k == 'title' || k == 'artist') ? Song.sanitize(v) : v),
              )).toList(),
          didYouMean: didYouMean,
        );
      }
    } catch (e) {
      debugPrint('[ApiClient] searchGlobal backend notice: $e');
    }

    // Graceful offline/direct fallback with language filter
    try {
      final saavnSongs = await SaavnClient.search(clean, limit: 15, language: targetLang);
      final albums = await SaavnClient.searchAlbums(clean, limit: 6);
      final artists = await SaavnClient.searchArtists(clean, limit: 6);

      Map<String, dynamic>? top;
      if (saavnSongs.isNotEmpty) {
        final s = saavnSongs.first;
        top = {
          'type': 'song',
          'id': s.id,
          'title': s.title,
          'artist': s.artist,
          'cover_url': s.coverUrl,
          'duration': s.duration,
        };
      }

      return SearchResultBundle(
        topResult: top,
        songs: saavnSongs,
        artists: artists,
        albums: albums,
      );
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'ApiClient.search');
      return null;
    }
  }

  static Future<List<String>> searchSuggestions(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];

    try {
      final uri = Uri.parse('$baseUrl/api/music/search/suggestions').replace(queryParameters: {'query': clean});
      final response = await UnifiedHttpClient.get(uri, headers: _headers, timeout: const Duration(seconds: 4));
      if (response.statusCode == 429) {
        _notifyRateLimit(_parseRetryAfterSeconds(response));
        return await YouTubeClient.getSearchSuggestions(clean);
      }
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data is List && data.isNotEmpty) {
          return data.map((e) => e.toString()).toList();
        } else if (data['suggestions'] is List && (data['suggestions'] as List).isNotEmpty) {
          return (data['suggestions'] as List).map((e) => e.toString()).toList();
        }
      }
    } catch (e) {
      debugPrint('[ApiClient] searchSuggestions notice: $e');
    }
    // Zero-server fallback: Query client-side Google/YouTube autocomplete directly on device
    return await YouTubeClient.getSearchSuggestions(clean);
  }

  // ================= 3. Smart Shuffle (100% On-Device Markov & Artist Dispersion) ================= //

  /// Executes intelligent on-device shuffle permutation with 0ms network latency.
  /// Strictly prevents server PR from corrupting local playback orders or user algorithm choices.
  static Future<List<String>> fetchSmartShuffle(List<Song> queue, Song? currentSong) async {
    return onDeviceSmartShuffle(queue, currentSong);
  }

  /// Pure algorithmic on-device nearest-neighbor shuffle chain with strict artist dispersion.
  static List<String> onDeviceSmartShuffle(List<Song> queue, Song? currentSong) {
    if (queue.length <= 1) return queue.map((s) => s.id).toList();

    final remaining = List<Song>.from(queue);
    final List<String> orderedIds = [];

    Song active = currentSong ?? remaining.first;
    if (queue.any((s) => s.id == active.id)) {
      orderedIds.add(active.id);
      remaining.removeWhere((s) => s.id == active.id);
    }

    final recentArtists = <String>[QueueCooldownManager.normalizeArtistKey(active.primaryArtist)];

    while (remaining.isNotEmpty) {
      Song? bestCandidate;
      double bestScore = -double.infinity;

      final hasAlternativeArtists = remaining.any((s) =>
          QueueCooldownManager.normalizeArtistKey(s.primaryArtist) != recentArtists.last);

      for (final candidate in remaining) {
        double score = 0.0;
        final candArtist = QueueCooldownManager.normalizeArtistKey(candidate.primaryArtist);

        // 1. Strict Anti-Clustering: penalize same artist back-to-back if alternative artists exist
        if (candArtist.isNotEmpty && candArtist != 'various artists') {
          if (candArtist == recentArtists.last && hasAlternativeArtists) {
            score -= 10.0;
          } else if (recentArtists.contains(candArtist)) {
            // Penalize artist if played within the last 2 tracks
            score -= 3.0;
          } else {
            // Reward fresh, diverse artist
            score += 4.0;
          }
        }

        // 2. Cooldown check: heavily penalize cooling-down artists/tracks
        if (QueueCooldownManager.isArtistCoolingDown(candidate.primaryArtist)) {
          score -= 8.0;
        }

        // 3. Audio flow alignment: smooth duration transitions
        final diff = (candidate.duration - active.duration).abs();
        if (diff < 45) {
          score += 2.0;
        }

        // 4. Subtle jitter to avoid deterministic loops
        score += (DateTime.now().microsecond % 100) / 100.0;

        if (score > bestScore) {
          bestScore = score;
          bestCandidate = candidate;
        }
      }

      final chosen = bestCandidate ?? remaining.first;
      orderedIds.add(chosen.id);
      remaining.removeWhere((s) => s.id == chosen.id);
      active = chosen;

      recentArtists.add(QueueCooldownManager.normalizeArtistKey(chosen.primaryArtist));
      if (recentArtists.length > 3) {
        recentArtists.removeAt(0);
      }
    }

    return orderedIds;
  }

  // ================= 4. Multi-Source Bulletproof Lyrics ================= //

  static bool isSyncedLrc(String lyrics) {
    return RegExp(r'\[\d{2}:\d{2}').hasMatch(lyrics);
  }

  static Future<String?> fetchLyrics(Song song) async {
    // 0. Stage 0: Embedded Song Lyrics if already synced LRC
    if (song.lyrics != null && song.lyrics!.isNotEmpty && isSyncedLrc(song.lyrics!)) {
      return song.lyrics;
    }

    final cleanedTitle = YouTubeClient.cleanTitle(song.title);
    final cleanedArtist = song.artist.replaceAll(RegExp(r'\b(topic|vevo)\b', caseSensitive: false), '').trim();
    String? fallbackPlainLyrics;

    // 1. Stage 1: Primary Direct LRCLIB Public API for Synced LRC (0 API Keys, Instant)
    try {
      final uri = Uri.parse('https://lrclib.net/api/get').replace(queryParameters: {
        'track_name': cleanedTitle,
        'artist_name': cleanedArtist,
        if (song.duration > 0) 'duration': song.duration.toString(),
      });

      final response = await http.get(uri, headers: {
        'User-Agent': 'PaatuPadava/2.1.0 (https://github.com/TGAshwinYT/Paatu_Padava)',
      }).timeout(const Duration(seconds: 4));

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final synced = data['syncedLyrics']?.toString();
        if (synced != null && synced.trim().isNotEmpty && isSyncedLrc(synced)) {
          return Song.sanitize(synced.trim());
        }
        final plain = data['plainLyrics']?.toString();
        if (plain != null && plain.trim().isNotEmpty) {
          fallbackPlainLyrics ??= Song.sanitize(plain.trim());
        }
      }
    } catch (e) {
      debugPrint('[ApiClient] Stage 1 Direct LRCLIB notice: $e');
    }

    // 1.5. Stage 1.5: Direct LRCLIB Fuzzy Search fallback
    if (fallbackPlainLyrics == null) {
      try {
        final searchUri = Uri.parse('https://lrclib.net/api/search').replace(queryParameters: {
          'q': '$cleanedTitle $cleanedArtist'.trim(),
        });
        final searchRes = await http.get(searchUri, headers: {
          'User-Agent': 'PaatuPadava/2.1.0 (https://github.com/TGAshwinYT/Paatu_Padava)',
        }).timeout(const Duration(seconds: 3));

        if (searchRes.statusCode == 200) {
          final List list = json.decode(searchRes.body);
          for (final item in list) {
            final synced = item['syncedLyrics']?.toString();
            if (synced != null && synced.trim().isNotEmpty && isSyncedLrc(synced)) {
              return Song.sanitize(synced.trim());
            }
            final plain = item['plainLyrics']?.toString();
            if (plain != null && plain.trim().isNotEmpty) {
              fallbackPlainLyrics ??= Song.sanitize(plain.trim());
            }
          }
        }
      } catch (e) {
        debugPrint('[ApiClient] Stage 1.5 LRCLIB search notice: $e');
      }
    }

    // 2. Stage 2: Try Direct JioSaavn Regional Lyrics API
    if (song.source != 'youtube' && song.id.isNotEmpty && song.id.length != 11) {
      try {
        final uri = Uri.parse('https://www.jiosaavn.com/api.php').replace(queryParameters: {
          '__call': 'lyrics.getLyrics',
          '_format': 'json',
          '_marker': '0',
          'api_version': '4',
          'ctx': 'web6dot0',
          'lyrics_id': song.id,
        });

        final response = await UnifiedHttpClient.get(uri, timeout: const Duration(seconds: 4));
        if (response.statusCode == 200) {
          final data = json.decode(response.body);
          final lyrics = data['lyrics']?.toString();
          if (lyrics != null && lyrics.trim().isNotEmpty) {
            final formatted = lyrics.replaceAll('<br>', '\n').replaceAll('<br/>', '\n').trim();
            final sanitized = Song.sanitize(formatted);
            if (isSyncedLrc(sanitized)) {
              return sanitized;
            }
            fallbackPlainLyrics ??= sanitized;
          }
        }
      } catch (e) {
        debugPrint('[ApiClient] JioSaavn lyrics stage notice: $e');
      }
    }

    // 3. Stage 3: Backend Fallback (non-blocking 2.5s timeout)
    try {
      final uri = Uri.parse('$baseUrl/api/music/lyrics').replace(queryParameters: {
        'title': cleanedTitle,
        'artist': cleanedArtist,
        if (song.duration > 0) 'duration': song.duration.toString(),
        if (song.language != null && song.language!.isNotEmpty) 'language': song.language!,
      });

      final response = await UnifiedHttpClient.get(uri, headers: _headers, timeout: const Duration(milliseconds: 2500));
      if (response.statusCode == 429) {
        _notifyRateLimit(_parseRetryAfterSeconds(response));
        return fallbackPlainLyrics ?? song.lyrics;
      }
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final synced = data['syncedLyrics']?.toString();
        if (synced != null && synced.trim().isNotEmpty && isSyncedLrc(synced)) {
          return Song.sanitize(synced.trim());
        }
        final plain = (data['plainLyrics'] ?? data['lyrics'])?.toString();
        if (plain != null && plain.trim().isNotEmpty) {
          fallbackPlainLyrics ??= Song.sanitize(plain.trim());
        }
      }
    } catch (e) {
      debugPrint('[ApiClient] Backend lyrics stage notice: $e');
    }

    // 4. Return best fallback plain lyrics or embedded plain lyrics
    return fallbackPlainLyrics ?? song.lyrics;
  }

  /// Searches LRCLIB database for alternative lyrics candidates
  static Future<List<Map<String, dynamic>>> searchLyricsCandidates(String query) async {
    try {
      final uri = Uri.parse('https://lrclib.net/api/search').replace(queryParameters: {
        'q': query.trim(),
      });
      final response = await http.get(uri, headers: {
        'User-Agent': 'PaatuPadava/2.1.0 (https://github.com/TGAshwinYT/Paatu_Padava)',
      }).timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final List data = json.decode(response.body);
        return data.whereType<Map<String, dynamic>>().toList();
      }
    } catch (e) {
      AppLogger.log('ApiClient', 'LrcLib search fallback: $e');
    }
    return [];
  }

  // ================= 5. Bulletproof Spotify Playlist Import ================= //

  static Future<Map<String, dynamic>?> previewSpotifyPlaylist(String url) async {
    // 1. Client-Side Spotify Service with recursive pagination & anonymous token
    try {
      final meta = await SpotifyImportService.fetchSpotifyMetadata(url);
      if (meta != null) {
        return {
          'title': meta.title,
          'thumbnail': meta.coverUrl,
          'cover_url': meta.coverUrl,
          'total_tracks': meta.totalTracks,
          'track_count': meta.totalTracks,
          'sample_tracks': meta.tracks.take(6).map((t) => {'title': t.title, 'artist': t.artist}).toList(),
          'tracks': meta.tracks.map((t) => {'title': t.title, 'artist': t.artist, 'duration': t.durationSeconds}).toList(),
        };
      }
    } catch (e) {
      AppLogger.log('ApiClient', 'Client-side Spotify preview notice: $e');
    }

    // 2. Try Backend Resolver
    try {
      final uri = Uri.parse('$baseUrl/api/playlists/preview-spotify');
      final response = await http.post(
        uri,
        headers: _headers,
        body: json.encode({'url': url.trim()}),
      ).timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        return json.decode(response.body) as Map<String, dynamic>;
      }
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'ApiClient.previewSpotifyPlaylist backend');
    }

    return null;
  }

  static Future<List<Song>> importSpotifyPlaylist(String url, {String? customTitle}) async {
    // 1. Client-Side Spotify Import Service with Bloomee Two-Tier matching & duration tolerance
    try {
      final meta = await SpotifyImportService.fetchSpotifyMetadata(url);
      if (meta != null && meta.tracks.isNotEmpty) {
        final result = await SpotifyImportService.importPlaylistWithProgress(
          metadata: meta,
          onProgress: (_, __, ___, ____, _____) {},
        );
        if (result.importedSongs.isNotEmpty) {
          return result.importedSongs;
        }
      }
    } catch (e) {
      AppLogger.log('ApiClient', 'Client-side Spotify import notice: $e');
    }

    // 2. Backend Fallback
    try {
      final uri = Uri.parse('$baseUrl/api/playlists/import-spotify');
      final response = await http.post(
        uri,
        headers: _headers,
        body: json.encode({
          'url': url.trim(),
          if (customTitle != null) 'custom_title': customTitle,
        }),
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final tracks = data['tracks'] ?? data['songs'] ?? [];
        if (tracks is List && tracks.isNotEmpty) {
          return _mapSongs(tracks);
        }
      }
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'ApiClient.importSpotifyPlaylist backend');
    }

    return [];
  }

  // ================= 6. YouTube Music Top Charts & Trending ================= //

  static Future<List<Song>> fetchYouTubeTrending({String? language}) async {
    final langs = language != null
        ? <String>[language]
        : (SettingsManager.preferredLanguages.isNotEmpty
            ? SettingsManager.preferredLanguages.take(3).toList()
            : <String>['Tamil']);
    try {
      final batches = await Future.wait(
        langs.map((lang) async {
          final songs = await YouTubeClient.search('Trending $lang Hit Songs', limit: 20);
          final filtered = SongRepository.filterByLanguage(songs, lang);
          return filtered.isNotEmpty ? filtered : songs;
        }),
      );
      final merged = <Song>[];
      final seen = <String>{};
      final maxLen = batches.fold<int>(0, (m, b) => b.length > m ? b.length : m);
      for (int i = 0; i < maxLen; i++) {
        for (final batch in batches) {
          if (i < batch.length && seen.add(batch[i].id)) {
            merged.add(batch[i]);
          }
        }
      }
      return merged;
    } catch (e) {
      AppLogger.log('ApiClient', 'fetchYouTubeTrending fallback: $e');
      return [];
    }
  }

  // ================= Helpers ================= //

  static List<Song> _mapSongs(List<dynamic> list) {
    final List<Song> songs = [];
    for (final item in list) {
      if (item is Map) {
        final stream = item['audio_url'] ?? item['audioUrl'] ?? item['stream_url'] ?? item['streamUrl'];
        final cover = item['cover_url'] ?? item['coverUrl'] ?? item['image'] ?? '';
        final lang = item['language']?.toString() ?? item['lang']?.toString();
        songs.add(Song(
          id: item['id']?.toString() ?? '',
          title: Song.sanitize(item['title'] ?? item['name'], fallback: 'Unknown Title'),
          artist: Song.sanitize(item['artist'] ?? item['primaryArtists'] ?? item['singers'], fallback: 'Unknown Artist'),
          album: Song.sanitize(item['album'], fallback: 'Unknown Album'),
          albumId: item['album_id']?.toString() ?? item['albumId']?.toString(),
          artistId: item['artist_id']?.toString() ?? item['artistId']?.toString(),
          coverUrl: cover.toString(),
          streamUrl: stream?.toString(),
          duration: int.tryParse(item['duration']?.toString() ?? '0') ?? 0,
          source: (item['source']?.toString() == 'youtube' || (item['id']?.toString().length == 11)) ? 'youtube' : 'saavn',
          language: lang?.toLowerCase().trim(),
        ));
      }
    }
    return songs;
  }

  /// Fetches consolidated home feed payload from /api/music/home-feed.
  /// Returns a single payload containing madeForYou, trending, newReleases,
  /// featuredAlbums, and popularArtists.
  static Future<Map<String, dynamic>?> getHomeFeed(String language) async {
    try {
      final uri = Uri.parse('$baseUrl/api/music/home-feed?language=${Uri.encodeComponent(language)}');
      final response = await UnifiedHttpClient.get(
        uri,
        headers: _headers,
        timeout: const Duration(seconds: 6),
      );
      if (response.statusCode == 200) {
        return json.decode(response.body) as Map<String, dynamic>;
      }
    } catch (e) {
      AppLogger.log('ApiClient', 'getHomeFeed error: $e');
    }
    return null;
  }
}

