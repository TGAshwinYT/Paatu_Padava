import 'dart:convert';

import 'package:html_unescape/html_unescape.dart';
import 'package:http/http.dart' as http;

import '../platform/app_logger.dart';
import '../youtube_client.dart';
import 'api_client.dart';
import 'saavn_client.dart';

/// Fallback lyrics providers extracted from [LyricsClient]:
/// - YouTube closed captions (trying current upload, then lyric-video searches)
/// - Backend `/api/music/lyrics/synced` (`syncedlyrics` multi-provider)
/// - JioSaavn multi-hit plain lyrics
/// - Lyrics.ovh plain lyrics (with safe `pathSegments` URL encoding)
class LyricsFallbackProviders {
  LyricsFallbackProviders._();

  static final HtmlUnescape _unescape = HtmlUnescape();
  static final RegExp _saavnIdPattern = RegExp(r'^[A-Za-z0-9_-]{6,10}$');

  static Future<String?> fetchYouTubeCaptionsMultiCandidate({
    required String trackId,
    required String title,
    required String primaryArtist,
  }) async {
    if (trackId.length == 11) {
      try {
        final direct = await YouTubeClient.fetchVideoCaptions(trackId);
        if (direct != null && direct.trim().isNotEmpty) {
          return direct;
        }
      } catch (e) {
        AppLogger.debug(
          'LyricsFallbackProviders',
          'Direct YT caption notice ($trackId): $e',
        );
      }
    }

    final candidateIds = <String>[];
    try {
      final queries = <String>[
        '$title $primaryArtist lyric video'.trim(),
        '$title $primaryArtist'.trim(),
      ];
      for (final q in queries) {
        if (q.isEmpty) continue;
        final matches = await YouTubeClient.search(q, limit: 3);
        for (final m in matches) {
          if (m.id.length != 11 ||
              m.id == trackId ||
              candidateIds.contains(m.id)) {
            continue;
          }
          if (m.artist.toLowerCase().endsWith('- topic') &&
              matches.length > 1) {
            continue;
          }
          candidateIds.add(m.id);
        }
        if (candidateIds.length >= 3) break;
      }
    } catch (e) {
      AppLogger.debug(
        'LyricsFallbackProviders',
        'YT caption search notice: $e',
      );
    }

    for (final videoId in candidateIds.take(3)) {
      try {
        final lrc = await YouTubeClient.fetchVideoCaptions(videoId);
        if (lrc != null && lrc.trim().isNotEmpty) {
          return lrc;
        }
      } catch (e) {
        AppLogger.debug(
          'LyricsFallbackProviders',
          'YT caption fetch notice ($videoId): $e',
        );
      }
    }
    return null;
  }

  static Future<String?> fetchBackendSyncedLyrics({
    required http.Client client,
    required String title,
    required String artist,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) return null;
    final base = ApiClient.baseUrl;
    if (base.isEmpty) return null;
    try {
      final uri = Uri.parse('$base/api/music/lyrics/synced').replace(
        queryParameters: {
          'title': cleanTitle,
          'artist': artist.trim(),
        },
      );
      final res = await client.get(uri).timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final data = json.decode(res.body);
      if (data is Map<String, dynamic> && data['synced'] == true) {
        final lrc = (data['lrc'] as String?)?.trim() ?? '';
        if (lrc.isNotEmpty) return lrc;
      }
    } catch (e) {
      AppLogger.debug(
        'LyricsFallbackProviders',
        'Backend syncedlyrics notice: $e',
      );
    }
    return null;
  }

  static Future<String?> fetchJioSaavnPlainLyrics({
    required http.Client client,
    required String trackId,
    required List<String> titleCandidates,
    required String primaryArtist,
  }) async {
    final triedIds = <String>{};

    Future<String?> fetchById(String saavnId) async {
      if (!triedIds.add(saavnId)) return null;
      final saavnUri = Uri.parse('https://www.jiosaavn.com/api.php').replace(
        queryParameters: {
          '__call': 'lyrics.getLyrics',
          '_format': 'json',
          '_marker': '0',
          'api_version': '4',
          'ctx': 'web6dot0',
          'lyrics_id': saavnId,
        },
      );
      final res = await client.get(saavnUri).timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final data = json.decode(res.body);
      if (data is Map) {
        final raw = data['lyrics']?.toString().trim() ?? '';
        if (raw.isNotEmpty) {
          return _unescape
              .convert(raw.replaceAll('<br>', '\n').replaceAll('<br/>', '\n'))
              .trim();
        }
      }
      return null;
    }

    // Only treat trackId as a direct JioSaavn ID when it matches Saavn's 6-10 char format.
    if (_saavnIdPattern.hasMatch(trackId)) {
      try {
        final direct = await fetchById(trackId);
        if (direct != null && direct.isNotEmpty) return direct;
      } catch (e) {
        AppLogger.debug('LyricsFallbackProviders', 'Saavn direct ID notice: $e');
      }
    }

    for (final cand in titleCandidates.take(2)) {
      try {
        var searchSongs = await SaavnClient.search(
          '$cand $primaryArtist'.trim(),
          limit: 5,
        );
        if (searchSongs.isEmpty) {
          searchSongs = await SaavnClient.search(cand, limit: 5);
        }
        for (final song in searchSongs) {
          if (song.id.isEmpty) continue;
          final hit = await fetchById(song.id);
          if (hit != null && hit.isNotEmpty) return hit;
        }
      } catch (e) {
        AppLogger.debug('LyricsFallbackProviders', 'Saavn search notice: $e');
      }
    }
    return null;
  }

  static Uri buildLyricsOvhUri({
    required String title,
    required String artist,
  }) {
    return Uri(
      scheme: 'https',
      host: 'api.lyrics.ovh',
      pathSegments: ['v1', artist.trim(), title.trim()],
    );
  }

  static Future<String?> fetchLyricsOvhPlain({
    required http.Client client,
    required String title,
    required String artist,
  }) async {
    if (title.trim().isEmpty || artist.trim().isEmpty) return null;
    try {
      final uri = buildLyricsOvhUri(title: title, artist: artist);
      final res = await client.get(uri).timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final data = json.decode(res.body);
      if (data is Map<String, dynamic>) {
        final raw = (data['lyrics'] as String?)?.trim() ?? '';
        if (raw.length >= 20) return raw;
      }
    } catch (e) {
      AppLogger.debug('LyricsFallbackProviders', 'Lyrics.ovh notice: $e');
    }
    return null;
  }
}
