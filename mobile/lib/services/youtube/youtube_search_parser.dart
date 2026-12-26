import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../domain/models/track_entity.dart';
import '../../logic/track_quality_filter.dart';
import '../../domain/models/song.dart';
import '../platform/app_logger.dart';
import '../platform/artist_sanitizer.dart';
import 'youtube_title_cleaner.dart';
import 'unplayable_track_store.dart';

/// Parses YouTube InnerTube search responses (WEB & WEB_REMIX) and executes
/// direct YouTube Music track searches.
class YouTubeSearchParser {
  static int? parseCompactViewCount(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final cleaned = raw.toUpperCase().replaceAll(RegExp(r'[^0-9.KMB]'), '');
    if (cleaned.isEmpty) return null;
    double mult = 1.0;
    String numPart = cleaned;
    if (cleaned.endsWith('B')) {
      mult = 1e9;
      numPart = cleaned.substring(0, cleaned.length - 1);
    } else if (cleaned.endsWith('M')) {
      mult = 1e6;
      numPart = cleaned.substring(0, cleaned.length - 1);
    } else if (cleaned.endsWith('K')) {
      mult = 1e3;
      numPart = cleaned.substring(0, cleaned.length - 1);
    }
    final val = double.tryParse(numPart);
    return val == null ? null : (val * mult).round();
  }

  static int parseDurationMs(String? text) {
    if (text == null || text.trim().isEmpty) return 0;
    final parts = text.trim().split(':');
    if (parts.length == 2) {
      final m = int.tryParse(parts[0]) ?? 0;
      final s = int.tryParse(parts[1]) ?? 0;
      return ((m * 60) + s) * 1000;
    } else if (parts.length == 3) {
      final h = int.tryParse(parts[0]) ?? 0;
      final m = int.tryParse(parts[1]) ?? 0;
      final s = int.tryParse(parts[2]) ?? 0;
      return ((h * 3600) + (m * 60) + s) * 1000;
    }
    return 0;
  }

  /// Parses YouTube InnerTube WEB response into strongly typed [TrackEntity] list
  /// by recursively scanning all nodes for maps containing a "videoRenderer" key.
  static List<TrackEntity> parseWebSearchResponse(Map<String, dynamic> data, {int limit = 15}) {
    final List<TrackEntity> tracks = [];
    final Set<String> seenIds = {};

    void walkNode(dynamic node) {
      if (node == null || tracks.length >= limit) return;

      if (node is Map<String, dynamic>) {
        if (node.containsKey('videoRenderer')) {
          final vr = node['videoRenderer'];
          if (vr is Map<String, dynamic>) {
            final videoId = vr['videoId']?.toString() ?? '';
            if (videoId.isNotEmpty &&
                !seenIds.contains(videoId) &&
                !UnplayableTrackStore.isUnplayable(videoId)) {
              seenIds.add(videoId);

              String firstRunText(dynamic container) {
                final runs = container?['runs'];
                if (runs is List && runs.isNotEmpty) {
                  return runs[0]?['text']?.toString() ?? '';
                }
                return '';
              }

              final rawTitle = firstRunText(vr['title']).isNotEmpty
                  ? firstRunText(vr['title'])
                  : (vr['title']?['simpleText']?.toString() ?? '');
              final ownerText = firstRunText(vr['ownerText']);
              final longByline = firstRunText(vr['longBylineText']);
              final shortByline = firstRunText(vr['shortBylineText']);
              final rawArtist = ownerText.isNotEmpty
                  ? ownerText
                  : (longByline.isNotEmpty
                      ? longByline
                      : (shortByline.isNotEmpty ? shortByline : 'YouTube Music'));
              final durSimple = vr['lengthText']?['simpleText']?.toString();
              final durationMs = parseDurationMs(durSimple);
              final durationSec = durationMs ~/ 1000;
              final viewsText = vr['viewCountText']?['simpleText']?.toString() ??
                  vr['shortViewCountText']?['simpleText']?.toString();
              final viewCount = parseCompactViewCount(viewsText);
              final imageUrl = 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';

              final cleanAuthor = ArtistSanitizer.extractArtistFromVideo(rawTitle, rawArtist);

              // Drop hour-long jukeboxes / non-stop mixes / live streams (cannot be buffered in time).
              if (TrackQualityFilter.shouldKeep(title: rawTitle, durationSec: durationSec)) {
                tracks.add(TrackEntity(
                  id: videoId,
                  title: YouTubeTitleCleaner.cleanTitle(rawTitle),
                  artist: Song.sanitize(cleanAuthor.isNotEmpty ? cleanAuthor : rawArtist),
                  album: 'YouTube Music',
                  coverUrl: imageUrl,
                  duration: durationSec,
                  streamUrl: '',
                  source: 'youtube',
                  playCount: viewCount,
                ));
              }
            }
          }
        }
        for (final val in node.values) {
          walkNode(val);
          if (tracks.length >= limit) return;
        }
      } else if (node is List) {
        for (final elem in node) {
          walkNode(elem);
          if (tracks.length >= limit) return;
        }
      }
    }

    walkNode(data);
    return tracks;
  }

  /// Parses YouTube Music InnerTube WEB_REMIX search response into strongly typed [TrackEntity] list.
  /// Scans for `musicResponsiveListItemRenderer` and `musicCardShelfRenderer` with clean metadata.
  static List<TrackEntity> parseRemixSearchResponse(Map<String, dynamic> data, {int limit = 15}) {
    final List<TrackEntity> tracks = [];
    final Set<String> seenIds = {};

    void extractFromItem(Map<String, dynamic> item) {
      if (tracks.length >= limit) return;

      String? videoId = item['playlistItemData']?['videoId']?.toString();
      if (videoId == null || videoId.isEmpty) {
        final overlay = item['overlay']?['musicItemThumbnailOverlayRenderer'];
        final nav = overlay?['content']?['musicPlayButtonRenderer']?['playNavigationEndpoint']?['watchEndpoint'];
        videoId = nav?['videoId']?.toString();
      }
      if (videoId == null || videoId.isEmpty) {
        final nav = item['navigationEndpoint']?['watchEndpoint'];
        videoId = nav?['videoId']?.toString();
      }

      if (videoId == null ||
          videoId.isEmpty ||
          seenIds.contains(videoId) ||
          UnplayableTrackStore.isUnplayable(videoId)) {
        return;
      }
      seenIds.add(videoId);

      final flexCols = item['flexColumns'] as List<dynamic>? ?? [];
      String title = '';
      if (flexCols.isNotEmpty) {
        final col0 = flexCols[0] as Map<String, dynamic>?;
        final runs = col0?['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'] as List<dynamic>? ?? [];
        title = runs.map((r) => r['text']?.toString() ?? '').join().trim();
      }

      String artist = 'YouTube Music';
      String album = 'YouTube Music';
      int durationSec = 0;

      if (flexCols.length > 1) {
        final col1 = flexCols[1] as Map<String, dynamic>?;
        final runs = col1?['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'] as List<dynamic>? ?? [];
        final List<String> artists = [];

        for (final r in runs) {
          if (r is! Map<String, dynamic>) continue;
          final t = r['text']?.toString().trim() ?? '';
          final lower = t.toLowerCase();
          if (t.isEmpty ||
              t == '•' ||
              t == '·' ||
              t == ',' ||
              t == '&' ||
              lower.contains('views') ||
              lower.contains('plays') ||
              lower.contains('monthly') ||
              RegExp(r'^\d{4}$').hasMatch(t)) {
            continue;
          }

          final browseId = r['navigationEndpoint']?['browseEndpoint']?['browseId']?.toString() ?? '';

          if (RegExp(r'^\d+:\d+(:\d+)?$').hasMatch(t)) {
            final ms = parseDurationMs(t);
            durationSec = ms ~/ 1000;
          } else if (browseId.startsWith('UC') || browseId.contains('artist')) {
            artists.add(t);
          } else if (browseId.startsWith('MPREb_') || browseId.contains('release_detail')) {
            album = t;
          } else if (artists.isEmpty && t != 'Song' && t != 'Video') {
            artists.add(t);
          }
        }
        if (artists.isNotEmpty) {
          artist = artists.join(', ');
        }
      }

      final thumbs = item['thumbnail']?['musicThumbnailRenderer']?['thumbnail']?['thumbnails'] as List<dynamic>? ?? [];
      String coverUrl = 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';
      if (thumbs.isNotEmpty) {
        final lastThumb = thumbs.last as Map<String, dynamic>?;
        final rawUrl = lastThumb?['url']?.toString() ?? '';
        if (rawUrl.isNotEmpty) {
          coverUrl = rawUrl.replaceAll(RegExp(r'=w\d+-h\d+.*'), '=w544-h544-l90-rj');
        }
      }

      if (title.isNotEmpty && TrackQualityFilter.shouldKeep(title: title, durationSec: durationSec)) {
        final cleanAuthor = ArtistSanitizer.extractArtistFromVideo(title, artist);
        tracks.add(TrackEntity(
          id: videoId,
          title: YouTubeTitleCleaner.cleanTitle(title),
          artist: Song.sanitize(cleanAuthor.isNotEmpty ? cleanAuthor : artist),
          album: album,
          coverUrl: coverUrl,
          duration: durationSec,
          streamUrl: '',
          source: 'youtube',
        ));
      }
    }

    void walkNode(dynamic node) {
      if (node == null || tracks.length >= limit) return;

      if (node is Map<String, dynamic>) {
        if (node.containsKey('musicResponsiveListItemRenderer')) {
          final item = node['musicResponsiveListItemRenderer'];
          if (item is Map<String, dynamic>) {
            extractFromItem(item);
          }
        }

        for (final val in node.values) {
          walkNode(val);
          if (tracks.length >= limit) return;
        }
      } else if (node is List) {
        for (final elem in node) {
          walkNode(elem);
          if (tracks.length >= limit) return;
        }
      }
    }

    walkNode(data);
    return tracks;
  }

  /// Direct client-side YouTube Music search using WEB_REMIX client context.
  /// Hits `https://music.youtube.com/youtubei/v1/search` with the Songs filter.
  static Future<List<TrackEntity>> searchMusicTracks(String query, {int limit = 15}) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];

    try {
      final uri = Uri.parse('https://music.youtube.com/youtubei/v1/search?prettyPrint=false');
      final payload = jsonEncode({
        'context': {
          'client': {
            'clientName': 'WEB_REMIX',
            'clientVersion': '1.20260101.01.00',
            'gl': 'IN',
            'hl': 'en',
          }
        },
        'query': clean,
        'params': 'EgWKAQIIAWoKEAUQAxAEEAkQBQ%3D%3D',
      });

      final response = await http.post(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          'Referer': 'https://music.youtube.com/',
          'Accept': '*/*',
        },
        body: payload,
      ).timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>?;
        if (data != null) {
          final tracks = parseRemixSearchResponse(data, limit: limit);
          if (tracks.isNotEmpty) {
            return tracks;
          }
        }
      }
    } catch (e) {
      AppLogger.log('YouTubeClient', 'InnerTube WEB_REMIX search notice for "$clean": $e. Falling back to WEB.');
    }
    return [];
  }
}
