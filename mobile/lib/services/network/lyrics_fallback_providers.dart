import 'dart:convert';

import 'package:http/http.dart' as http;

import '../platform/app_logger.dart';
import '../youtube_client.dart';

/// Additional fallback providers extracted from [LyricsClient] to improve hit
/// rate on YouTube tracks (multi-candidate closed captions) and English/global
/// tracks (Lyrics.ovh) while keeping `lyrics_client.dart` modular.
class LyricsFallbackProviders {
  LyricsFallbackProviders._();

  static Future<String?> fetchYouTubeCaptionsMultiCandidate({
    required String trackId,
    required String title,
    required String primaryArtist,
  }) async {
    final candidateIds = <String>[];
    if (trackId.length == 11) {
      candidateIds.add(trackId);
    }

    if (candidateIds.isEmpty) {
      try {
        final queries = <String>[
          '$title $primaryArtist lyric video'.trim(),
          '$title $primaryArtist'.trim(),
        ];
        for (final q in queries) {
          if (q.isEmpty) continue;
          final matches = await YouTubeClient.search(q, limit: 3);
          for (final m in matches) {
            if (m.id.length == 11 && !candidateIds.contains(m.id)) {
              // Auto-generated Topic tracks rarely have closed captions.
              if (m.artist.toLowerCase().endsWith('- topic') &&
                  matches.length > 1) {
                continue;
              }
              candidateIds.add(m.id);
            }
          }
          if (candidateIds.length >= 3) break;
        }
      } catch (e) {
        AppLogger.debug('LyricsFallbackProviders', 'YT caption search notice: $e');
      }
    }

    for (final videoId in candidateIds.take(3)) {
      try {
        final lrc = await YouTubeClient.fetchVideoCaptions(videoId);
        if (lrc != null && lrc.trim().isNotEmpty) {
          return lrc;
        }
      } catch (e) {
        AppLogger.debug(
            'LyricsFallbackProviders', 'YT caption fetch notice ($videoId): $e');
      }
    }
    return null;
  }

  static Future<String?> fetchLyricsOvhPlain({
    required String title,
    required String artist,
  }) async {
    if (title.trim().isEmpty || artist.trim().isEmpty) return null;
    try {
      final uri = Uri.https(
        'api.lyrics.ovh',
        '/v1/${artist.trim()}/${title.trim()}',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 3));
      if (res.statusCode != 200) return null;
      final data = json.decode(res.body);
      if (data is Map<String, dynamic>) {
        final raw = (data['lyrics'] as String?)?.trim() ?? '';
        if (raw.length >= 20) {
          return raw;
        }
      }
    } catch (e) {
      AppLogger.debug('LyricsFallbackProviders', 'Lyrics.ovh notice: $e');
    }
    return null;
  }

  /// Tries YouTube multi-candidate closed captions first, then Lyrics.ovh plain
  /// lyrics, converting plain text via [toAutoTimedLrc] when needed.
  static Future<String?> fetchBestFallbackLrc({
    required String trackId,
    required String title,
    required String candidateTitle,
    required String primaryArtist,
    required int durationSeconds,
    required String Function(String plain, int durationSeconds) toAutoTimedLrc,
  }) async {
    final ytLrc = await fetchYouTubeCaptionsMultiCandidate(
      trackId: trackId,
      title: title,
      primaryArtist: primaryArtist,
    );
    if (ytLrc != null && ytLrc.trim().isNotEmpty) {
      return ytLrc;
    }
    final ovhPlain = await fetchLyricsOvhPlain(
      title: candidateTitle,
      artist: primaryArtist,
    );
    if (ovhPlain != null) {
      return toAutoTimedLrc(ovhPlain, durationSeconds);
    }
    return null;
  }
}
