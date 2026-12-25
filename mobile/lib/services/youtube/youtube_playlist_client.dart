import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../../domain/models/song.dart';
import '../platform/app_logger.dart';
import '../platform/artist_sanitizer.dart';
import 'youtube_title_cleaner.dart';

/// Handles YouTube search suggestions, URL track resolution, and playlist import/search.
class YouTubePlaylistClient {
  /// Works with sub-40ms latency directly on device with zero-server dependency.
  static final RegExp _suggestionJunkRegex = RegExp(
    r'\b(whatsapp\s*status|status\s*video|status|reels?|shorts?|reaction|review|interview|scenes?|dialogues?|comedy|ringtones?|download|4k\s*status|full\s*screen|black\s*screen|bgm\s*ringtone)\b',
    caseSensitive: false,
  );

  /// Validates whether a suggestion term is genuine music query vs video junk.
  static bool isJunkSuggestion(String term) =>
      _suggestionJunkRegex.hasMatch(term.toLowerCase());

  static Future<List<String>> getSearchSuggestions(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];
    try {
      final uri = Uri.parse(
        'https://suggestqueries.google.com/complete/search?client=youtube&ds=yt&q=${Uri.encodeComponent(clean)}',
      );
      final response = await http.get(uri).timeout(const Duration(milliseconds: 1500));
      if (response.statusCode == 200) {
        String body = response.body.trim();
        if (body.startsWith('window.google.ac.h(') && body.endsWith(')')) {
          body = body.substring('window.google.ac.h('.length, body.length - 1);
        }
        final decoded = jsonDecode(body);
        if (decoded is List && decoded.length >= 2 && decoded[1] is List) {
          final List<String> suggestions = [];
          for (final item in decoded[1]) {
            if (item is List && item.isNotEmpty) {
              final term = item[0]?.toString().trim();
              if (term != null && term.isNotEmpty && !isJunkSuggestion(term)) {
                suggestions.add(term);
              }
            } else if (item is String && item.trim().isNotEmpty && !isJunkSuggestion(item.trim())) {
              suggestions.add(item.trim());
            }
          }
          if (suggestions.isNotEmpty) return suggestions;
        }
      }
    } catch (e) {
      // Fallback to firefox client format
      try {
        final uriFallback = Uri.parse(
          'https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q=${Uri.encodeComponent(clean)}',
        );
        final res = await http.get(uriFallback).timeout(const Duration(milliseconds: 1500));
        if (res.statusCode == 200) {
          final decoded = jsonDecode(res.body);
          if (decoded is List && decoded.length >= 2 && decoded[1] is List) {
            return (decoded[1] as List)
                .map((e) => e.toString().trim())
                .where((s) => s.isNotEmpty && !isJunkSuggestion(s))
                .toList();
          }
        }
      } catch (e) {
        AppLogger.debug('YoutubeClient', 'Handled exception: $e');
      }
      AppLogger.log('YouTubeClient', 'Search suggestions notice: $e');
    }
    return [];
  }

  /// Resolves track metadata directly from a shared YouTube or YouTube Music URL.
  static Future<Song?> resolveTrackFromUrl(YoutubeExplode yt, String url) async {
    final videoId = YouTubeTitleCleaner.extractVideoId(url);
    if (videoId == null) return null;

    try {
      final video = await yt.videos.get(VideoId(videoId)).timeout(const Duration(seconds: 10));
      final cleanAuthor = ArtistSanitizer.extractArtistFromVideo(video.title, video.author);
      final highThumb = video.thumbnails.highResUrl;
      final safeThumb = (highThumb.isNotEmpty && highThumb.startsWith('http'))
          ? (highThumb.startsWith('http://') ? highThumb.replaceFirst('http://', 'https://') : highThumb)
          : 'https://img.youtube.com/vi/${video.id.value}/hqdefault.jpg';

      return Song(
        id: video.id.value,
        title: YouTubeTitleCleaner.cleanTitle(video.title),
        artist: Song.sanitize(cleanAuthor),
        album: 'YouTube Music',
        coverUrl: safeThumb,
        duration: video.duration?.inSeconds ?? 0,
        source: 'youtube',
      );
    } catch (e) {
      AppLogger.recordError(e, null, context: 'YouTubeClient.resolveTrackFromUrl("$url")');
      return null;
    }
  }

  /// Client-side YouTube Playlist importer.
  static Future<List<Song>> getPlaylistTracks(
    YoutubeExplode yt,
    String playlistIdOrUrl, {
    int limit = 150,
    void Function(String notice)? onWarning,
  }) async {
    final playlistId = YouTubeTitleCleaner.extractPlaylistId(playlistIdOrUrl) ?? playlistIdOrUrl.trim();
    if (playlistId.isEmpty) return [];

    final List<Song> tracks = [];
    final Set<String> seenIds = {};
    try {
      final pId = PlaylistId(playlistId);
      final videoStream = yt.playlists.getVideos(pId);
      await for (final video in videoStream) {
        if (tracks.length >= limit) {
          final msg = 'Playlist truncated at $limit tracks.';
          AppLogger.log('YouTubeClient', msg);
          onWarning?.call(msg);
          break;
        }
        final vId = video.id.value;
        if (vId.isEmpty || !seenIds.add(vId)) continue;

        final dur = video.duration?.inSeconds ?? 0;
        final titleLower = video.title.toLowerCase();
        final isNonMusic = RegExp(
          r'\b(full movie|interview|press meet|public review|reaction video|speech|full press meet)\b',
          caseSensitive: false,
        ).hasMatch(titleLower);
        if (isNonMusic) continue;

        final cleanAuthor = ArtistSanitizer.extractArtistFromVideo(video.title, video.author);
        final highThumb = video.thumbnails.highResUrl;
        final safeThumb = (highThumb.isNotEmpty && highThumb.startsWith('http'))
            ? (highThumb.startsWith('http://') ? highThumb.replaceFirst('http://', 'https://') : highThumb)
            : 'https://img.youtube.com/vi/$vId/hqdefault.jpg';

        tracks.add(Song(
          id: vId,
          title: YouTubeTitleCleaner.cleanTitle(video.title),
          artist: Song.sanitize(cleanAuthor),
          album: 'YouTube Playlist',
          coverUrl: safeThumb,
          duration: dur,
          source: 'youtube',
        ));
      }
    } catch (e) {
      AppLogger.recordError(e, null, context: 'YouTubeClient.getPlaylistTracks("$playlistId")');
      onWarning?.call('Playlist loaded partially (${tracks.length} tracks) due to a network error.');
    }
    return tracks;
  }

  static Future<List<Map<String, dynamic>>> searchPlaylists(
    YoutubeExplode yt,
    String query, {
    int limit = 15,
  }) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];

    final List<Map<String, dynamic>> playlists = [];
    try {
      final results = await yt.search.searchContent(clean, filter: TypeFilters.playlist);
      for (final item in results) {
        if (playlists.length >= limit) break;
        if (item is SearchPlaylist) {
          final count = item.videoCount;
          final title = YouTubeTitleCleaner.cleanTitle(item.title);
          final thumb = item.thumbnails.isNotEmpty
              ? item.thumbnails.first.url.toString()
              : '';
          final safeThumb = (thumb.isNotEmpty && thumb.startsWith('http://'))
              ? thumb.replaceFirst('http://', 'https://')
              : thumb;

          playlists.add({
            'id': item.id.value,
            'title': title,
            'subtitle': count > 0 ? '$count tracks • YouTube' : 'YouTube Playlist',
            'image': safeThumb,
            'song_count': count,
            'source': 'youtube',
            'type': 'playlist',
          });
        }
      }
    } catch (e) {
      AppLogger.log('YouTubeClient', 'searchPlaylists notice: $e');
    }
    return playlists;
  }
}
