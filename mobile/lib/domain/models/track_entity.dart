import 'dart:convert';
import 'dart:io';
import 'package:audio_service/audio_service.dart';
import 'package:html_unescape/html_unescape.dart';
import '../../services/network/cover_art_resolver.dart';
import '../../services/network/des_decrypt.dart';

/// Unified Clean Architecture Domain Entity for all audio tracks in Paatu Paadava.
/// Guarantees centralized string sanitization, deduplication across multi-source catalogs,
/// and bidirectional interop with audio player handlers and persistence layers.
class TrackEntity {
  static final HtmlUnescape _unescape = HtmlUnescape();

  /// Centralized robust string sanitization via HtmlUnescape
  static String sanitize(dynamic text, {String fallback = ''}) {
    if (text == null) return fallback;
    final str = text.toString().trim();
    if (str.isEmpty) return fallback;
    try {
      final unescaped = _unescape.convert(str).trim();
      return unescaped.isEmpty ? fallback : unescaped;
    } catch (_) {
      return str.isEmpty ? fallback : str;
    }
  }

  final String id;
  final String title;
  final String artist;
  final String album;
  final String? albumId;
  final String? artistId;
  final String coverUrl;
  final String? encryptedMediaUrl;
  String? _streamUrl;
  /// Ephemeral runtime stream URL. Never treated as permanent data.
  /// Signed CDN URLs expire in 2-6 hours and must be resolved Just-In-Time (JIT) via StreamResolver.
  String? get streamUrl {
    if (_streamUrl == null && encryptedMediaUrl != null && encryptedMediaUrl!.isNotEmpty) {
      _streamUrl = DesDecrypt.decrypt(encryptedMediaUrl!);
    }
    return _streamUrl;
  }
  set streamUrl(String? value) => _streamUrl = value;
  int duration;
  int get durationMs => duration * 1000;
  set durationMs(int ms) => duration = ms ~/ 1000;
  bool isDownloaded;
  String? localFilePath;
  String? localCoverPath;
  int? downloadedAt;
  String source; // 'saavn', 'youtube', 'offline'
  String? lyrics;
  final String? language;
  final String? composer;
  final String? matchedLyricSnippet;
  final int? playCount;
  final bool isSmartRecommended;
  final bool isUserEnqueued;
  final String? addedBy;

  TrackEntity({
    required this.id,
    required String title,
    required String artist,
    String album = '',
    this.albumId,
    this.artistId,
    required this.coverUrl,
    String? streamUrl,
    this.encryptedMediaUrl,
    this.duration = 0,
    this.isDownloaded = false,
    this.localFilePath,
    this.localCoverPath,
    this.downloadedAt,
    this.source = 'saavn',
    this.lyrics,
    this.language,
    this.composer,
    this.matchedLyricSnippet,
    this.playCount,
    this.isSmartRecommended = false,
    this.isUserEnqueued = false,
    this.addedBy,
    this.versions = const [],
  })  : _streamUrl = streamUrl,
        title = sanitize(title, fallback: 'Unknown Title'),
        artist = sanitize(artist, fallback: 'Unknown Artist'),
        album = sanitize(album, fallback: 'Unknown Album');

  final List<TrackEntity> versions;

  /// Canonical deduplication key: normalizes title and artist to match tracks across sources
  String get deduplicationKey => '${title.trim().toLowerCase()}_${artist.trim().toLowerCase()}';

  /// Primary artist: extracts the first primary artist before commas, ampersands, or feature tags
  String get primaryArtist {
    final lower = artist.toLowerCase();
    final parts = lower.split(RegExp(r'[,&/|]|\bfeat\.?\b|\bft\.?\b|\bwith\b'));
    final first = parts.isNotEmpty ? parts.first.trim() : lower.trim();
    return first.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Normalized title: strips brackets, parentheses (From film, remix, lofi tags), punctuation
  String get normalizedTitle {
    return title
        .toLowerCase()
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\b(remix|lofi|lo-fi|live|acoustic|cover|soundtrack|ost)\b', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Core song title key stripped of all film/video tags, brackets, and version markers.
  /// Used for cross-source, cross-artist deduplication.
  String get cleanTitleKey {
    var text = title.toLowerCase();
    text = text.replaceAll(RegExp(r'^@[a-z0-9_.]+\s*[-:|~–—]?\s*'), ' ');
    text = text.replaceAll(RegExp(r'\|.*$'), ' ');
    text = text.replaceAll(RegExp(r'\([^)]*\)'), ' ')
               .replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
    text = text.replaceAll(
      RegExp(
        r'\b(from|lyric|lyrical|lyrics|video|official|audio|single|song|remix|lofi|lo-fi|full video|hd|4k|teaser|trailer|ost|track|thalaivar alappara|promo)\b',
        caseSensitive: false,
      ),
      ' ',
    );
    return text
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Normalized album: strips brackets and punctuation
  String get normalizedAlbum {
    return album
        .toLowerCase()
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Duration bucketed into 3-second bands (±3s tolerance)
  int get durationBand => (duration > 0) ? (duration / 3).round() * 3 : 0;

  /// Base key for grouping all releases, dubs, and versions of the same song
  String get canonicalBaseKey => '${normalizedTitle}___$primaryArtist';

  /// Strict key for identical recording/track matching (normalized title + primary artist + duration ±3s)
  String get canonicalSongKey => '${normalizedTitle}___${primaryArtist}___$durationBand';

  /// Tags version type like Remix, Lofi, Live, From film, Acoustic, Cover, or Original
  String get versionTag {
    final lower = title.toLowerCase();
    if (RegExp(r'\b(remix|mix|club)\b', caseSensitive: false).hasMatch(lower)) return 'Remix';
    if (RegExp(r'\b(lofi|lo-fi|chill|slowed)\b', caseSensitive: false).hasMatch(lower)) return 'Lofi';
    if (RegExp(r'\b(live|unplugged|concert)\b', caseSensitive: false).hasMatch(lower)) return 'Live';
    if (RegExp(r'\b(acoustic|piano)\b', caseSensitive: false).hasMatch(lower)) return 'Acoustic';
    if (RegExp(r'\b(cover|tribute)\b', caseSensitive: false).hasMatch(lower)) return 'Cover';
    if (RegExp(r'\b(from|soundtrack|film|ost)\b', caseSensitive: false).hasMatch(lower)) return 'From film';
    return 'Original';
  }

  /// Checks if artwork is official high-res album art rather than a video thumbnail
  bool get hasOfficialAlbumArt {
    if (coverUrl.isEmpty) return false;
    final lower = coverUrl.toLowerCase();
    if (lower.contains('ytimg.com') || lower.contains('youtube.com')) return false;
    return lower.contains('saavncdn.com') || lower.contains('jiosaavn') || source == 'saavn';
  }

  /// Groups versions of the same song into one canonical TrackEntity with attached versions
  static List<TrackEntity> groupTracks(List<TrackEntity> tracks, {String? preferredLanguage}) {
    if (tracks.isEmpty) return [];

    final Map<String, List<TrackEntity>> groups = {};
    for (final track in tracks) {
      final key = track.canonicalBaseKey;
      groups.putIfAbsent(key, () => []).add(track);
    }

    final List<TrackEntity> result = [];
    final prefLangLower = preferredLanguage?.toLowerCase().trim();

    for (final group in groups.values) {
      if (group.isEmpty) continue;

      // Sort group members to elect the best primary track:
      // 1. Prefer official album art (JioSaavn high-res)
      // 2. Prefer JioSaavn source over YouTube
      // 3. Prefer matching preferred language
      // 4. Prefer Original over Remix/Lofi for primary entry
      group.sort((a, b) {
        if (a.hasOfficialAlbumArt && !b.hasOfficialAlbumArt) return -1;
        if (!a.hasOfficialAlbumArt && b.hasOfficialAlbumArt) return 1;

        if (a.source == 'saavn' && b.source != 'saavn') return -1;
        if (a.source != 'saavn' && b.source == 'saavn') return 1;

        if (prefLangLower != null && prefLangLower.isNotEmpty) {
          final aMatch = a.language?.toLowerCase() == prefLangLower;
          final bMatch = b.language?.toLowerCase() == prefLangLower;
          if (aMatch && !bMatch) return -1;
          if (!aMatch && bMatch) return 1;
        }

        final aIsOriginal = a.versionTag == 'Original';
        final bIsOriginal = b.versionTag == 'Original';
        if (aIsOriginal && !bIsOriginal) return -1;
        if (!aIsOriginal && bIsOriginal) return 1;

        return 0;
      });

      final primary = group.first;
      final alternateVersions = group.skip(1).toList();

      result.add(TrackEntity(
        id: primary.id,
        title: primary.title,
        artist: primary.artist,
        album: primary.album,
        albumId: primary.albumId,
        artistId: primary.artistId,
        coverUrl: primary.coverUrl,
        streamUrl: primary._streamUrl,
        encryptedMediaUrl: primary.encryptedMediaUrl,
        duration: primary.duration,
        isDownloaded: primary.isDownloaded,
        localFilePath: primary.localFilePath,
        downloadedAt: primary.downloadedAt,
        source: primary.source,
        lyrics: primary.lyrics,
        language: primary.language,
        isSmartRecommended: primary.isSmartRecommended,
        isUserEnqueued: primary.isUserEnqueued,
        versions: alternateVersions,
      ));
    }

    return result;
  }

  /// Checks whether this track is the same musical recording, cover, or cross-language dub of another track
  bool isSameSongOrDub(TrackEntity other) {
    if (id.isNotEmpty && id == other.id) return true;
    if (canonicalBaseKey == other.canonicalBaseKey) return true;
    if (canonicalSongKey == other.canonicalSongKey) return true;

    // 1. Cross-Artist Clean Title Match
    final bool sameTitle = cleanTitleKey.isNotEmpty &&
        other.cleanTitleKey.isNotEmpty &&
        cleanTitleKey == other.cleanTitleKey;

    final bool durationMatch = duration > 0 &&
        other.duration > 0 &&
        (duration - other.duration).abs() <= 8;

    final bool sameAlbum = normalizedAlbum.isNotEmpty &&
        normalizedAlbum != 'unknown album' &&
        normalizedAlbum == other.normalizedAlbum;

    if (sameTitle && (durationMatch || sameAlbum || source == 'youtube' || other.source == 'youtube')) {
      return true;
    }

    // 2. Cross-language dub matching
    final bool sameArtist = primaryArtist.isNotEmpty &&
        other.primaryArtist.isNotEmpty &&
        primaryArtist == other.primaryArtist;

    final lowerTitle = cleanTitleKey;
    final otherLower = other.cleanTitleKey;
    final dubRegex = RegExp(r'\b(telugu|tamil|hindi|kannada|malayalam|dubbed|dub|version)\b');
    final bool hasDubKeyword = dubRegex.hasMatch(title.toLowerCase()) ||
        dubRegex.hasMatch(other.title.toLowerCase()) ||
        dubRegex.hasMatch(album.toLowerCase()) ||
        dubRegex.hasMatch(other.album.toLowerCase());

    final bool substringTitleMatch = (lowerTitle.isNotEmpty && otherLower.isNotEmpty) &&
        (lowerTitle.contains(otherLower) || otherLower.contains(lowerTitle));

    final bool tightDuration = duration > 0 &&
        other.duration > 0 &&
        (duration - other.duration).abs() <= 4;

    if (sameArtist && (durationMatch || tightDuration)) {
      if (substringTitleMatch || hasDubKeyword || sameAlbum) {
        return true;
      }
    }

    return false;
  }

  /// Seamless unified model bridge (identity no-op)
  TrackEntity toSong() => this;
  TrackEntity toTrackEntity() => this;

  /// Seamless factory conversion bridge (identity no-op)
  static TrackEntity fromSong(TrackEntity song) => song;
  static TrackEntity fromTrackEntity(TrackEntity track) => track;

  /// Studio-grade clean title for system lock screen and notification display.
  String get displayTitle {
    var text = title.trim();
    if (text.contains('|')) {
      final parts = text.split('|');
      if (parts.first.trim().isNotEmpty) {
        text = parts.first.trim();
      }
    }
    text = text.replaceAll(RegExp(r'\[(official\s*)?(video|music\s*video|audio|lyric(al)?\s*video|hd|4k|visualizer|teaser|trailer)\]', caseSensitive: false), '').trim();
    text = text.replaceAll(RegExp(r'-\s*(official\s*)?(video|music\s*video|audio|lyric(al)?\s*video|hd|4k).*$', caseSensitive: false), '').trim();
    return text.isNotEmpty ? text : title;
  }

  /// Studio-grade clean subtitle (Artist • Album) for system lock screen display.
  String get displaySubtitle {
    final cleanArt = artist.trim();
    final cleanAlb = (album.trim().isNotEmpty && album.toLowerCase() != 'unknown album' && album.toLowerCase() != cleanArt.toLowerCase())
        ? album.trim()
        : '';
    if (cleanAlb.isNotEmpty && !cleanArt.toLowerCase().contains(cleanAlb.toLowerCase())) {
      return '$cleanArt • $cleanAlb';
    }
    return cleanArt;
  }

  /// Converts to audio_service MediaItem for lock screen and system notification
  MediaItem toMediaItem() {
    final cached = CoverArtResolver.getCachedCover(id);
    final effectiveCover = (cached != null && cached.isNotEmpty) ? cached : coverUrl;
    String? normalizedLocalCover;
    if (localCoverPath != null) {
      normalizedLocalCover = localCoverPath!.startsWith('file://')
          ? (Uri.tryParse(localCoverPath!)?.toFilePath() ?? localCoverPath)
          : localCoverPath;
    }
    final localArtExists = normalizedLocalCover != null && File(normalizedLocalCover).existsSync();
    final effectiveArtUri = localArtExists
        ? Uri.file(normalizedLocalCover)
        : (effectiveCover.isNotEmpty
            ? (effectiveCover.startsWith('file://')
                ? Uri.tryParse(effectiveCover)
                : (effectiveCover.startsWith('/') || effectiveCover.contains(':\\')
                    ? Uri.file(effectiveCover)
                    : Uri.tryParse(effectiveCover)))
            : null);
    return MediaItem(
      id: id,
      title: displayTitle,
      displayTitle: displayTitle,
      displaySubtitle: displaySubtitle,
      displayDescription: album,
      artist: artist,
      album: album,
      duration: duration > 0 ? Duration(seconds: duration) : null,
      artUri: effectiveArtUri,
      extras: {
        'coverUrl': coverUrl,
        'streamUrl': _streamUrl,
        'encryptedMediaUrl': encryptedMediaUrl,
        'source': source,
        'isDownloaded': isDownloaded,
        'localFilePath': localFilePath,
        'localCoverPath': normalizedLocalCover ?? localCoverPath,
        'language': language,
        'composer': composer,
        'matchedLyricSnippet': matchedLyricSnippet,
        'isSmartRecommended': isSmartRecommended,
        'isUserEnqueued': isUserEnqueued,
        'addedBy': addedBy,
        'deduplicationKey': deduplicationKey,
      },
    );
  }

  /// Creates a TrackEntity from an audio_service MediaItem
  factory TrackEntity.fromMediaItem(MediaItem item) {
    final rawArt = item.artUri;
    final isFileUri = rawArt != null && rawArt.isScheme('file');
    final remoteCover = item.extras?['coverUrl']?.toString() ?? '';
    final resolvedCover = remoteCover.isNotEmpty && !remoteCover.startsWith('file://') && !remoteCover.startsWith('/')
        ? remoteCover
        : (isFileUri ? rawArt.toFilePath() : (rawArt?.toString() ?? ''));
    final resolvedLocalCover = item.extras?['localCoverPath']?.toString() ??
        (isFileUri ? rawArt.toFilePath() : null);

    return TrackEntity(
      id: item.id,
      title: item.title,
      artist: item.artist ?? 'Unknown Artist',
      album: item.album ?? '',
      duration: item.duration?.inSeconds ?? 0,
      coverUrl: resolvedCover,
      streamUrl: item.extras?['streamUrl']?.toString(),
      encryptedMediaUrl: item.extras?['encryptedMediaUrl']?.toString(),
      source: item.extras?['source']?.toString() ?? 'saavn',
      isDownloaded: item.extras?['isDownloaded'] == true,
      localFilePath: item.extras?['localFilePath']?.toString(),
      localCoverPath: resolvedLocalCover,
      language: item.extras?['language']?.toString(),
      composer: item.extras?['composer']?.toString(),
      isSmartRecommended: item.extras?['isSmartRecommended'] == true,
      isUserEnqueued: item.extras?['isUserEnqueued'] == true,
      addedBy: item.extras?['addedBy']?.toString(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'title': title,
      'artist': artist,
      'album': album,
      'albumId': albumId,
      'artistId': artistId,
      'coverUrl': coverUrl,
      'streamUrl': _streamUrl,
      'encryptedMediaUrl': encryptedMediaUrl,
      'duration': duration,
      'isDownloaded': isDownloaded,
      'localFilePath': localFilePath,
      'localCoverPath': localCoverPath,
      'downloadedAt': downloadedAt,
      'source': source,
      'lyrics': lyrics,
      'language': language,
      'composer': composer,
      'matchedLyricSnippet': matchedLyricSnippet,
      'playCount': playCount,
      'isSmartRecommended': isSmartRecommended,
      'isUserEnqueued': isUserEnqueued,
      'addedBy': addedBy,
      'deduplicationKey': deduplicationKey,
    };
  }

  factory TrackEntity.fromMap(Map<dynamic, dynamic> map) {
    return TrackEntity(
      id: map['id']?.toString() ?? map['song_id']?.toString() ?? '',
      title: sanitize(map['title'], fallback: 'Unknown Title'),
      artist: sanitize(map['artist'], fallback: 'Unknown Artist'),
      album: sanitize(map['album'], fallback: 'Unknown Album'),
      albumId: map['albumId']?.toString() ?? map['album_id']?.toString(),
      artistId: map['artistId']?.toString() ?? map['artist_id']?.toString(),
      coverUrl: map['coverUrl']?.toString() ?? map['cover_url']?.toString() ?? map['image']?.toString() ?? '',
      streamUrl: map['streamUrl']?.toString() ?? map['audio_url']?.toString(),
      encryptedMediaUrl: map['encryptedMediaUrl']?.toString() ?? map['encrypted_media_url']?.toString(),
      duration: int.tryParse(map['duration']?.toString() ?? '0') ?? 0,
      isDownloaded: map['isDownloaded'] == true,
      localFilePath: map['localFilePath']?.toString() ?? map['local_file_path']?.toString(),
      localCoverPath: map['localCoverPath']?.toString() ?? map['local_cover_path']?.toString(),
      downloadedAt: int.tryParse(map['downloadedAt']?.toString() ?? map['downloaded_at']?.toString() ?? '0'),
      source: map['source']?.toString() ?? 'saavn',
      lyrics: map['lyrics'] != null ? sanitize(map['lyrics']) : null,
      language: map['language']?.toString(),
      composer: map['composer']?.toString(),
      matchedLyricSnippet: map['matchedLyricSnippet']?.toString(),
      playCount: int.tryParse(map['playCount']?.toString() ?? map['play_count']?.toString() ?? ''),
      isSmartRecommended: map['isSmartRecommended'] == true || map['is_smart_recommended'] == true,
      isUserEnqueued: map['isUserEnqueued'] == true || map['is_user_enqueued'] == true,
      addedBy: map['addedBy']?.toString() ?? map['added_by']?.toString(),
    );
  }

  /// Creates a unified TrackEntity directly from a curated SQLite master CatalogSong entry
  factory TrackEntity.fromCatalogSong(dynamic catalogSong) {
    final credit = (catalogSong.singers != null && catalogSong.singers.isNotEmpty)
        ? catalogSong.singers
        : (catalogSong.composer ?? '');
    return TrackEntity(
      id: catalogSong.id?.toString() ?? '',
      title: catalogSong.title?.toString() ?? '',
      artist: credit.toString(),
      album: (catalogSong.movieTitle != null && catalogSong.movieTitle.isNotEmpty)
          ? catalogSong.movieTitle.toString()
          : 'Single',
      coverUrl: catalogSong.coverUrl?.toString() ?? '',
      streamUrl: catalogSong.audioUrl?.toString(),
      duration: catalogSong.duration is int ? catalogSong.duration as int : 0,
      source: catalogSong.source?.toString() ?? 'saavn',
      language: catalogSong.language?.toString(),
      composer: catalogSong.composer?.toString(),
    );
  }

  String toJson() => json.encode(toMap());

  factory TrackEntity.fromJson(String source) => TrackEntity.fromMap(json.decode(source));

  TrackEntity copyWith({
    String? id,
    String? title,
    String? artist,
    String? album,
    String? albumId,
    String? artistId,
    String? coverUrl,
    String? streamUrl,
    String? encryptedMediaUrl,
    int? duration,
    bool? isDownloaded,
    String? localFilePath,
    String? localCoverPath,
    int? downloadedAt,
    String? source,
    String? lyrics,
    String? language,
    String? composer,
    String? matchedLyricSnippet,
    int? playCount,
    bool? isSmartRecommended,
    bool? isUserEnqueued,
    String? addedBy,
    List<TrackEntity>? versions,
  }) {
    return TrackEntity(
      id: id ?? this.id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      albumId: albumId ?? this.albumId,
      artistId: artistId ?? this.artistId,
      coverUrl: coverUrl ?? this.coverUrl,
      streamUrl: streamUrl ?? _streamUrl,
      encryptedMediaUrl: encryptedMediaUrl ?? this.encryptedMediaUrl,
      duration: duration ?? this.duration,
      isDownloaded: isDownloaded ?? this.isDownloaded,
      localFilePath: localFilePath ?? this.localFilePath,
      localCoverPath: localCoverPath ?? this.localCoverPath,
      downloadedAt: downloadedAt ?? this.downloadedAt,
      source: source ?? this.source,
      lyrics: lyrics ?? this.lyrics,
      language: language ?? this.language,
      composer: composer ?? this.composer,
      matchedLyricSnippet: matchedLyricSnippet ?? this.matchedLyricSnippet,
      playCount: playCount ?? this.playCount,
      isSmartRecommended: isSmartRecommended ?? this.isSmartRecommended,
      isUserEnqueued: isUserEnqueued ?? this.isUserEnqueued,
      addedBy: addedBy ?? this.addedBy,
      versions: versions ?? this.versions,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TrackEntity &&
        (other.id == id || other.deduplicationKey == deduplicationKey);
  }

  @override
  int get hashCode => deduplicationKey.hashCode;

  @override
  String toString() => 'TrackEntity(id: $id, title: $title, artist: $artist, source: $source)';
}
