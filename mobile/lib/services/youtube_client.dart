import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../domain/models/song.dart';
import '../domain/models/track_entity.dart';
import 'network/saavn_client.dart';
import 'storage/settings_manager.dart';
import 'platform/app_logger.dart';
import 'platform/artist_sanitizer.dart';
import 'network/dynamic_scraper_config_service.dart';
import 'network/innertube_config_service.dart';
import 'youtube/youtube_header_utils.dart';
import 'youtube/youtube_playlist_client.dart';
import 'youtube/youtube_radio_client.dart';
import 'youtube/youtube_search_parser.dart';
import 'youtube/youtube_title_cleaner.dart';
import '../logic/track_quality_filter.dart';
import '../data/repositories/song_repository.dart';

part 'youtube/youtube_stream_resolver.dart';

class YouTubeClient {
  static YoutubeExplode? _ytInstance;
  static YoutubeExplode get _yt {
    _ytInstance ??= YoutubeExplode();
    return _ytInstance!;
  }

  /// Bounded set of video IDs confirmed permanently unplayable via YouTube InnerTube
  /// (geo-blocked, age-restricted, deleted, or members-only content).
  /// Capped at 200 entries — oldest evicted first. Survives the app session
  /// so the same video never re-attempts the full multi-tier resolution stack.
  static final _permanentFailCache = <String, String>{};
  static const int _permanentFailCacheMax = 200;

  /// Marks [videoId] as permanently unplayable on YouTube with the given [reason].
  /// Signals [StreamResolver] to skip YouTube and go directly to Saavn/Audius.
  static void markPermanentlyUnplayable(String videoId, String reason) {
    if (_permanentFailCache.containsKey(videoId)) return;
    if (_permanentFailCache.length >= _permanentFailCacheMax) {
      _permanentFailCache.remove(_permanentFailCache.keys.first);
    }
    _permanentFailCache[videoId] = reason;
    AppLogger.log('YouTubeClient', 'Marked $videoId as permanently unplayable: $reason');
  }

  /// Returns true if [videoId] is known to be permanently unplayable via YouTube.
  static bool isKnownUnplayable(String videoId) =>
      _permanentFailCache.containsKey(videoId);

  /// Returns the unplayability reason for [videoId], or null if not cached.
  static String? unplayableReason(String videoId) =>
      _permanentFailCache[videoId];

  /// Closes any idle YouTube HTTP sockets and resets client instance safely
  static void closeIdleClient() {
    try {
      _ytInstance?.close();
    } catch (e) {
      AppLogger.debug('YoutubeClient', 'Handled exception: $e');
    }
    _ytInstance = null;
  }

  /// Refreshes YoutubeExplode instance if previously closed
  static YoutubeExplode refreshClient() {
    closeIdleClient();
    _ytInstance = YoutubeExplode();
    return _ytInstance!;
  }

  static const String vrUserAgent = YouTubeHeaderUtils.vrUserAgent;
  static const String androidUserAgent = YouTubeHeaderUtils.androidUserAgent;

  /// High-integrity HTTP headers for Googlevideo CDN streams.
  static Map<String, String> get streamingHeaders => YouTubeHeaderUtils.streamingHeaders;

  /// True for URLs served by YouTube's media CDN / manifest endpoints.
  static bool isYouTubeStreamUrl(String url) => YouTubeHeaderUtils.isYouTubeStreamUrl(url);

  /// Returns the User-Agent that matches the client which issued [url].
  static String userAgentForUrl(String url) => YouTubeHeaderUtils.userAgentForUrl(url);

  /// HTTP headers the PLAYER or download manager must send for a YouTube stream [url].
  static Map<String, String> headersForUrl(String url) => YouTubeHeaderUtils.headersForUrl(url);

  /// Returns true if a Googlevideo stream URL's expire parameter is within 60 seconds of expiring or already expired.
  static bool isLinkExpired(String? url) => YouTubeHeaderUtils.isLinkExpired(url);

  /// Fetches the highest quality audio StreamInfo from YoutubeExplode
  static Future<AudioStreamInfo?> getBestAudioStreamInfo(String videoId) async {
    final cleanId = extractVideoId(videoId) ?? videoId.trim();
    if (cleanId.isEmpty) return null;
    try {
      final manifest = await _yt.videos.streamsClient
          .getManifest(
            cleanId,
            ytClients: [
              YoutubeApiClient.ios,
              YoutubeApiClient.androidVr,
              YoutubeApiClient.tv,
            ],
          )
          .timeout(const Duration(seconds: 16));
      final audioStreams = manifest.audioOnly;
      if (audioStreams.isEmpty) return null;

      final quality = SettingsManager.effectiveStreamingQuality;
      if (quality == '96kbps') {
        final low = audioStreams.where((s) => s.bitrate.kiloBitsPerSecond <= 100);
        if (low.isNotEmpty) return low.withHighestBitrate();
      }

      // AAC 140 (128kbps m4a) first for universal hardware decoding, then Opus 251
      for (final s in audioStreams) {
        if (s.tag == 140) return s;
      }
      for (final s in audioStreams) {
        if (s.tag == 251) return s;
      }
      return audioStreams.withHighestBitrate();
    } catch (e) {
      AppLogger.log('YouTubeClient', 'getBestAudioStreamInfo notice for $cleanId: $e');
      return null;
    }
  }

  /// Fetches direct video streaming URL (muxed 720p/360p or MP4 video) for YouTube Music Video playback
  static Future<String?> getBestVideoStreamUrl(String videoId) async {
    final cleanId = extractVideoId(videoId) ?? videoId.trim();
    if (cleanId.isEmpty) return null;
    try {
      final manifest = await _yt.videos.streamsClient
          .getManifest(
            cleanId,
            ytClients: [
              YoutubeApiClient.ios,
              YoutubeApiClient.androidVr,
              YoutubeApiClient.tv,
            ],
          )
          .timeout(const Duration(seconds: 16));
      // Prefer muxed streams (combined video + audio) for immediate hardware playback
      if (manifest.muxed.isNotEmpty) {
        final bestMuxed = manifest.muxed.withHighestBitrate();
        return bestMuxed.url.toString();
      }
      // Fallback to video-only MP4
      final mp4Streams = manifest.videoOnly.where((s) => s.container.name == 'mp4');
      if (mp4Streams.isNotEmpty) {
        return mp4Streams.withHighestBitrate().url.toString();
      }
      if (manifest.video.isNotEmpty) {
        return manifest.video.withHighestBitrate().url.toString();
      }
    } catch (e) {
      AppLogger.log('YouTubeClient', 'getBestVideoStreamUrl error for $cleanId: $e');
    }
    return null;
  }

  /// Resolves the 11-character YouTube video ID for any track using InnerTube + Explode search with title verification
  static Future<String?> resolveVideoIdForSong(Song song) async {
    if (song.source == 'youtube' && !song.id.startsWith('saavn_')) {
      final clean = extractVideoId(song.id);
      if (clean != null && clean.isNotEmpty) return clean;
      if (song.id.length == 11) return song.id;
    }
    for (final v in song.versions) {
      if (v.source == 'youtube' && !v.id.startsWith('saavn_')) {
        final clean = extractVideoId(v.id);
        if (clean != null && clean.isNotEmpty) return clean;
        if (v.id.length == 11) return v.id;
      }
    }

    final cleanTitleStr = cleanTitle(song.title);
    final rawArtist = song.artist.trim();
    final firstArtist = rawArtist.split(RegExp(r'[,&/]')).first.trim();
    final queries = [
      if (firstArtist.isNotEmpty && firstArtist != 'Various Artists')
        '$cleanTitleStr $firstArtist',
      cleanTitleStr,
      '${song.title} audio',
    ];

    for (final q in queries) {
      try {
        final tracks = await searchTracks(q, limit: 5).timeout(const Duration(seconds: 4), onTimeout: () => []);
        for (final t in tracks) {
          final candSong = t.toSong();
          if (verifyCandidateMatch(candSong, song)) {
            return t.id;
          }
        }
      } catch (e) {
        AppLogger.log('YouTubeClient', 'searchTracks notice for "$q": $e');
      }

      try {
        final searchList = await _yt.search.search(q).timeout(const Duration(seconds: 4));
        for (final video in searchList.take(5)) {
          final candSong = Song(
            id: video.id.value,
            title: video.title,
            artist: video.author,
            album: 'YouTube Music',
            coverUrl: '',
            duration: video.duration?.inSeconds ?? 0,
            source: 'youtube',
          );
          if (verifyCandidateMatch(candSong, song)) {
            return video.id.value;
          }
        }
      } catch (e) {
        AppLogger.log('YouTubeClient', 'ytExplode search notice for "$q": $e');
      }
    }

    return null;
  }

  /// Verifies candidate YouTube track matches the target song before playback
  static bool verifyCandidateMatch(Song candidate, Song target) {
    final normTarget = cleanTitle(target.title).toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ').trim();
    final normCand = cleanTitle(candidate.title).toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ').trim();
    if (normTarget.isEmpty || normCand.isEmpty) return false;

    // Check duration tolerance (up to 60s for YouTube music videos)
    if (target.duration > 0 && candidate.duration > 0) {
      final diff = (candidate.duration - target.duration).abs();
      if (diff > 60) return false;
    }

    // Direct containment
    if (normCand.contains(normTarget) || normTarget.contains(normCand)) {
      return true;
    }

    // Secondary check: candidate title may have inverted format (e.g. "Movie | Song Video")
    final rawCandClean = candidate.title.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ');
    if (rawCandClean.contains(normTarget)) {
      return true;
    }

    // Token overlap: at least 50% of target words in candidate
    final targetWords = normTarget.split(' ').where((w) => w.length > 2).toSet();
    final candWords = normCand.split(' ').where((w) => w.length > 2).toSet();
    if (targetWords.isNotEmpty && candWords.isNotEmpty) {
      final intersection = targetWords.intersection(candWords);
      if ((intersection.length / targetWords.length) >= 0.50) {
        return true;
      }
    }

    return false;
  }

  /// Exposes a bounded byte stream for chunked streaming via YoutubeExplode or HTTP Range
  static Stream<List<int>> getAudioByteStream(String videoId, {int? start, int? end}) async* {
    final cleanId = extractVideoId(videoId) ?? videoId.trim();
    final info = await getBestAudioStreamInfo(cleanId);
    if (info == null) {
      throw Exception('No audio stream info found for $cleanId');
    }

    final totalBytes = info.size.totalBytes;
    final reqStart = start ?? 0;
    final reqEnd = (end != null && end < totalBytes) ? end : totalBytes;

    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(info.url.toString()));
      request.headers.addAll({
        'User-Agent': androidUserAgent,
        'Range': 'bytes=$reqStart-${reqEnd > 0 ? reqEnd - 1 : ""}',
        'Accept': '*/*',
        'Connection': 'keep-alive',
      });
      final response = await client.send(request).timeout(const Duration(seconds: 20));
      yield* response.stream;
    } finally {
      client.close();
    }
  }

  static String cleanTitle(String title) => YouTubeTitleCleaner.cleanTitle(title);

  /// Extracts 11-character video ID from YouTube, YouTube Music, or youtu.be URLs
  static String? extractVideoId(String input) => YouTubeTitleCleaner.extractVideoId(input);

  /// Extracts playlist ID (e.g. PL..., RD..., etc.) from a YouTube playlist URL
  static String? extractPlaylistId(String input) => YouTubeTitleCleaner.extractPlaylistId(input);

  /// Direct client-side search autocomplete / suggestions via Google Suggest endpoint.
  /// Validates whether a suggestion term is genuine music query vs video junk
  static bool isJunkSuggestion(String term) => YouTubePlaylistClient.isJunkSuggestion(term);

  static Future<List<String>> getSearchSuggestions(String query) =>
      YouTubePlaylistClient.getSearchSuggestions(query);

  /// Resolves track metadata directly from a shared YouTube or YouTube Music URL.
  static Future<Song?> resolveTrackFromUrl(String url) =>
      YouTubePlaylistClient.resolveTrackFromUrl(_yt, url);

  /// Client-side YouTube Playlist importer.
  static Future<List<Song>> getPlaylistTracks(String playlistIdOrUrl, {int limit = 150}) =>
      YouTubePlaylistClient.getPlaylistTracks(_yt, playlistIdOrUrl, limit: limit);

  static Future<List<Map<String, dynamic>>> searchPlaylists(String query, {int limit = 15}) =>
      YouTubePlaylistClient.searchPlaylists(_yt, query, limit: limit);

  static int? parseCompactViewCount(String? raw) =>
      YouTubeSearchParser.parseCompactViewCount(raw);

  static List<TrackEntity> _parseWebSearchResponse(Map<String, dynamic> data, {int limit = 15}) =>
      YouTubeSearchParser.parseWebSearchResponse(data, limit: limit);

  /// Direct client-side YouTube Music search using WEB_REMIX client context.
  static Future<List<TrackEntity>> searchMusicTracks(String query, {int limit = 15}) =>
      YouTubeSearchParser.searchMusicTracks(query, limit: limit);

  /// Primary multi-tier client-side YouTube search:
  /// 1. Primary: YouTube Music WEB_REMIX endpoint (clean studio releases, zero non-music video junk)
  /// 2. Fallback: Standard YouTube WEB client context (for UGC, rare mashups, and live fan covers)
  /// 3. Fallback: YouTubeExplode scraper
  /// 4. Fallback: SaavnClient mirror
  static Future<List<TrackEntity>> searchTracks(String query, {int limit = 15}) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];

    // Tier 1: YouTube Music WEB_REMIX search (Pure music tracks with clean metadata)
    final musicTracks = await searchMusicTracks(clean, limit: limit);
    if (musicTracks.isNotEmpty) {
      return musicTracks;
    }

    // Tier 2: Standard YouTube WEB search
    try {
      final uri = Uri.parse('https://www.youtube.com/youtubei/v1/search?prettyPrint=false');
      final payload = jsonEncode({
        'context': {
          'client': {
            'clientName': 'WEB',
            'clientVersion': '2.20260101.00.00',
            'gl': 'IN',
            'hl': 'en',
          }
        },
        'query': clean,
      });

      final response = await http.post(
        uri,
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          'Referer': 'https://www.youtube.com/',
          'Accept': '*/*',
        },
        body: payload,
      ).timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>?;
        if (data != null) {
          final tracks = _parseWebSearchResponse(data, limit: limit);
          if (tracks.isNotEmpty) {
            return tracks;
          }
        }
      }
    } catch (e) {
      AppLogger.log('YouTubeClient', 'InnerTube WEB search notice for "$clean": $e.');
    }

    // High-res fallback using client-side YouTubeExplode if available
    try {
      final searchResults = await _yt.search.search(clean).timeout(const Duration(seconds: 8));
      final List<TrackEntity> ytExplodeTracks = [];
      for (final video in searchResults.take(limit)) {
        if (!TrackQualityFilter.shouldKeep(title: video.title, durationSec: video.duration?.inSeconds ?? 0)) continue;
        final rawAuthor = video.author;
        final cleanAuthor = ArtistSanitizer.extractArtistFromVideo(video.title, rawAuthor);
        final highThumb = video.thumbnails.highResUrl;
        final safeThumb = (highThumb.isNotEmpty && highThumb.startsWith('http'))
            ? (highThumb.startsWith('http://') ? highThumb.replaceFirst('http://', 'https://') : highThumb)
            : 'https://img.youtube.com/vi/${video.id.value}/hqdefault.jpg';

        ytExplodeTracks.add(TrackEntity(
          id: video.id.value,
          title: cleanTitle(video.title),
          artist: Song.sanitize(cleanAuthor),
          album: 'YouTube Music',
          coverUrl: safeThumb,
          duration: video.duration?.inSeconds ?? 0,
          streamUrl: '',
          source: 'youtube',
          playCount: video.engagement.viewCount > 0 ? video.engagement.viewCount : null,
        ));
      }
      if (ytExplodeTracks.isNotEmpty) {
        return ytExplodeTracks;
      }
    } catch (e) {
      AppLogger.debug('YoutubeClient', 'Handled exception: $e');
    }

    // FALLBACK GUARANTEE: If the YouTube HTTP request fails or parses 0 items,
    // automatically query SaavnClient.search(query) and map the results with source: 'youtube'
    // so the "YT Music" search chip NEVER shows "No results found" for valid queries like "Anirudh".
    try {
      final saavnMatches = await SaavnClient.search(clean, limit: limit);
      if (saavnMatches.isNotEmpty) {
        return saavnMatches.map((s) => TrackEntity(
          id: s.id,
          title: s.title,
          artist: s.artist,
          album: s.album,
          albumId: s.albumId,
          artistId: s.artistId,
          coverUrl: s.coverUrl,
          streamUrl: s.streamUrl ?? '',
          duration: s.duration,
          source: 'youtube',
        )).toList();
      }
    } catch (fallbackErr) {
      AppLogger.log('YouTubeClient', 'SaavnClient search fallback notice: $fallbackErr');
    }

    return [];
  }

  /// Primary search returning [Song] instances for app-wide player and queue compatibility.
  static Future<List<Song>> search(String query, {int limit = 15}) async {
    final tracks = await searchTracks(query, limit: limit);
    if (tracks.isNotEmpty) {
      return tracks.map((t) => t.toSong()).toList();
    }
    try {
      final saavnSongs = await SaavnClient.search(query, limit: limit);
      return saavnSongs.map((s) => s.copyWith(source: 'youtube')).toList();
    } catch (_) {
      return [];
    }
  }

  /// Fetches YouTube Music trending highlights for the specified language.
  static Future<List<Song>> getTrendingTracks({String language = 'Tamil', int limit = 15}) async {
    final query = '$language trending music songs';
    final songs = await search(query, limit: limit);
    final filtered = SongRepository.filterByLanguage(songs, language);
    return filtered.isNotEmpty ? filtered : songs;
  }

  /// Direct client-side YouTube Music InnerTube Next endpoint:
  /// `POST https://music.youtube.com/youtubei/v1/next`
  /// with `videoId: videoId` and `playlistId: "RDAMVM$videoId"`.
  /// Extracts authentic YT Music Up-Next automix tracks directly from `musicQueueRenderer`.
  static Future<List<Song>> getUpNextAutomix(String videoId, {int limit = 50}) =>
      YouTubeRadioClient.getUpNextAutomix(videoId, limit: limit);

  /// Walks the native YouTube Radio graph (RDAMVM$videoId) and applies Audio-First Master Filtering.
  static Future<List<Song>> getRadioTracks(
    Song seedSong, {
    int limit = 20,
    Set<String>? excludedArtists,
    Set<String>? excludedKeys,
  }) =>
      YouTubeRadioClient.getRadioTracks(
        () => _yt,
        seedSong,
        limit: limit,
        excludedArtists: excludedArtists,
        excludedKeys: excludedKeys,
      );

  /// Fetches related YouTube Music autoplay tracks for a seed song
  static Future<List<Song>> getRelatedSongs(Song seedSong, {int limit = 10}) =>
      YouTubeRadioClient.getRelatedSongs(() => _yt, seedSong, limit: limit);

  // In-memory stream cache with 3-hour TTL (Spotify & YouTube Music CDN rotation model)
  static final Map<String, _CachedAudioStream> _streamCache = {};

  /// Invalidates cached stream URL and blacklists [failedUrl] if provided.
  static void invalidateStream(String videoId, {String? failedUrl}) {
    final cleanId = extractVideoId(videoId) ?? videoId.trim();
    if (cleanId.isEmpty) return;
    if (failedUrl != null && failedUrl.isNotEmpty) {
      _recordFailedCandidateUrlImpl(cleanId, failedUrl);
    }
    final removed = _streamCache.remove(cleanId);
    if (removed != null) {
      _recordFailedCandidateUrlImpl(cleanId, removed.url);
      AppLogger.log('YouTubeClient', 'Invalidated stream cache for $cleanId');
    }
  }

  /// Clears all cached YouTube stream URLs (called when network interface transitions)
  static void clearStreamCache() {
    _streamCache.clear();
    _clearCandidateUrlCachesImpl();
    AppLogger.log('YouTubeClient', 'Cleared all cached YouTube stream URLs due to network interface transition');
  }

  /// Fast HTTP GET probe to verify whether a googlevideo.com or stream URL is playable
  /// and not 403-blocked by Google CDN. Returns true ONLY on HTTP 200 or 206.
  static Future<bool> probeStreamUrl(String url) => _probeStreamUrlImpl(url);

  static Future<String?> _resolveAndVerifyStream(String cleanId) =>
      _resolveAndVerifyStreamImpl(cleanId);

  /// Primary stream resolver for YouTube tracks.
  /// Queries InnerTube (ANDROID_VR & IOS) and YouTubeExplode, verifying via live HTTP probe.
  /// Returns null if all candidates fail or return 403 so StreamResolver triggers Smart Replace.
  static Future<String?> getStreamUrl(String videoId, {String? title, String? artist}) async {
    final cleanId = extractVideoId(videoId) ?? videoId.trim();
    if (cleanId.isEmpty) return null;

    final cached = _streamCache[cleanId];
    if (cached != null && !cached.isExpired) {
      if (!isLinkExpired(cached.url)) {
        return cached.url;
      }
      _streamCache.remove(cleanId);
    }

    final verifiedUrl = await _resolveAndVerifyStream(cleanId);
    if (verifiedUrl != null && verifiedUrl.isNotEmpty) {
      _streamCache[cleanId] = _CachedAudioStream(verifiedUrl, DateTime.now().add(const Duration(hours: 3)));
      return verifiedUrl;
    }

    return null;
  }

  /// Backward-compatible alias for [getStreamUrl]
  static Future<String?> getAudioStreamUrl(String videoId, {String? title, String? artist}) =>
      getStreamUrl(videoId, title: title, artist: artist);


  /// Fetches native timed subtitles/closed captions from a YouTube video if available.
  /// Converts closed captions into synchronized LRC string format.
  static Future<String?> fetchVideoCaptions(String videoId) async {
    if (videoId.length != 11) return null;
    try {
      final manifest = await _yt.videos.closedCaptions.getManifest(VideoId(videoId)).timeout(const Duration(seconds: 8));
      if (manifest.tracks.isEmpty) return null;

      // Prefer tracks in non-auto-generated English, Tamil, Hindi, or first available track
      ClosedCaptionTrackInfo? selectedTrack;
      for (final t in manifest.tracks) {
        if (!t.isAutoGenerated) {
          selectedTrack = t;
          break;
        }
      }
      selectedTrack ??= manifest.tracks.firstOrNull;
      if (selectedTrack == null) return null;

      final captionTrack = await _yt.videos.closedCaptions.get(selectedTrack).timeout(const Duration(seconds: 4));
      if (captionTrack.captions.isEmpty) return null;

      final buffer = StringBuffer();
      for (final c in captionTrack.captions) {
        final text = Song.sanitize(c.text.replaceAll('\n', ' ').trim());
        if (text.isEmpty) continue;
        final ms = c.offset.inMilliseconds;
        final min = ms ~/ 60000;
        final sec = (ms % 60000) ~/ 1000;
        final hundredths = (ms % 1000) ~/ 10;
        final minStr = min.toString().padLeft(2, '0');
        final secStr = sec.toString().padLeft(2, '0');
        final msStr = hundredths.toString().padLeft(2, '0');
        buffer.writeln('[$minStr:$secStr.$msStr] $text');
      }

      final lrc = buffer.toString().trim();
      if (lrc.isNotEmpty) {
        AppLogger.log('YouTubeClient', 'Resolved native YouTube closed captions for $videoId (${captionTrack.captions.length} lines)');
        return lrc;
      }
    } catch (e) {
      AppLogger.log('YouTubeClient', 'fetchVideoCaptions notice for $videoId: $e');
    }
    return null;
  }

  static void dispose() {
    closeIdleClient();
  }
}

/// Instance wrapper for [YouTubeClient] supporting OOP test and injection workflows.
class YoutubeClient {
  Future<List<Song>> search(String query, {int limit = 15}) => YouTubeClient.search(query, limit: limit);
  Future<List<TrackEntity>> searchTracks(String query, {int limit = 15}) => YouTubeClient.searchTracks(query, limit: limit);
  Future<String?> getStreamUrl(String videoId, {String? title, String? artist}) => YouTubeClient.getStreamUrl(videoId, title: title, artist: artist);
  Future<String?> getAudioStreamUrl(String videoId, {String? title, String? artist}) => YouTubeClient.getAudioStreamUrl(videoId, title: title, artist: artist);
}

class _CachedAudioStream {
  final String url;
  final DateTime expiresAt;
  _CachedAudioStream(this.url, this.expiresAt);
  bool get isExpired => DateTime.now().isAfter(expiresAt);
}
