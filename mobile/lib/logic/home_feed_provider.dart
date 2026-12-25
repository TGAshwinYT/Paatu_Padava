import 'dart:async';
import 'package:flutter/foundation.dart';
import '../domain/models/song.dart';
import '../services/auth/auth_manager.dart';
import '../services/storage/settings_manager.dart';
import '../services/storage/history_manager.dart';
import '../services/network/saavn_client.dart';
import '../services/network/api_client.dart';
import '../data/repositories/song_repository.dart';

import '../domain/models/app_error.dart';
import '../services/platform/error_handler.dart';
import '../services/youtube_client.dart';
import '../services/platform/artist_sanitizer.dart';
import '../services/spotify/spotify_import_service.dart';
import '../services/storage/cache_manager.dart';
import '../services/storage/recent_containers_manager.dart';
import 'stream_resolver.dart';
import 'client_home_feed_engine.dart';
import '../domain/models/track_entity.dart';
import '../domain/models/home_feed_models.dart';

import 'package:paatu_padava_mobile/services/platform/app_logger.dart';

class HomeFeedState {
  final List<Song> madeForYou;
  final List<Song> trendingMerged;
  final List<Song> youtubeTrending;
  final List<Song> spotifyTop10;
  final List<Song> newReleases;
  final List<Map<String, dynamic>> popularArtists;
  final List<Map<String, dynamic>> featuredAlbums;
  final List<Song> recentHistory;
  final HeroShowcase? heroShowcase;
  final List<RankedChartSong> top10Charts;
  final List<FeelingMix> feelingMixes;
  final List<Song> quickPicks;
  final List<HomeQuickTile> quickTiles;
  final List<DailyMix> dailyMixes;
  final List<DecadeMix> decadeMixes;
  final String homeFilter;
  final String activeFeeling;
  final bool isLoading;
  final String? error;
  final AppError? appError;

  const HomeFeedState({
    this.madeForYou = const [],
    this.trendingMerged = const [],
    this.youtubeTrending = const [],
    this.spotifyTop10 = const [],
    this.newReleases = const [],
    this.popularArtists = const [],
    this.featuredAlbums = const [],
    this.recentHistory = const [],
    this.heroShowcase,
    this.top10Charts = const [],
    this.feelingMixes = const [],
    this.quickPicks = const [],
    this.quickTiles = const [],
    this.dailyMixes = const [],
    this.decadeMixes = const [],
    this.homeFilter = 'all',
    this.activeFeeling = 'all',
    this.isLoading = false,
    this.error,
    this.appError,
  });

  bool get isEmpty =>
      madeForYou.isEmpty &&
      trendingMerged.isEmpty &&
      youtubeTrending.isEmpty &&
      spotifyTop10.isEmpty &&
      newReleases.isEmpty &&
      popularArtists.isEmpty &&
      featuredAlbums.isEmpty &&
      quickTiles.isEmpty &&
      dailyMixes.isEmpty &&
      decadeMixes.isEmpty &&
      (heroShowcase == null || heroShowcase!.tracks.isEmpty);

  HomeFeedState copyWith({
    List<Song>? madeForYou,
    List<Song>? trendingMerged,
    List<Song>? youtubeTrending,
    List<Song>? spotifyTop10,
    List<Song>? newReleases,
    List<Map<String, dynamic>>? popularArtists,
    List<Map<String, dynamic>>? featuredAlbums,
    List<Song>? recentHistory,
    HeroShowcase? heroShowcase,
    List<RankedChartSong>? top10Charts,
    List<FeelingMix>? feelingMixes,
    List<Song>? quickPicks,
    List<HomeQuickTile>? quickTiles,
    List<DailyMix>? dailyMixes,
    List<DecadeMix>? decadeMixes,
    String? homeFilter,
    String? activeFeeling,
    bool? isLoading,
    String? error,
    AppError? appError,
  }) {
    return HomeFeedState(
      madeForYou: madeForYou ?? this.madeForYou,
      trendingMerged: trendingMerged ?? this.trendingMerged,
      youtubeTrending: youtubeTrending ?? this.youtubeTrending,
      spotifyTop10: spotifyTop10 ?? this.spotifyTop10,
      newReleases: newReleases ?? this.newReleases,
      popularArtists: popularArtists ?? this.popularArtists,
      featuredAlbums: featuredAlbums ?? this.featuredAlbums,
      recentHistory: recentHistory ?? this.recentHistory,
      heroShowcase: heroShowcase ?? this.heroShowcase,
      top10Charts: top10Charts ?? this.top10Charts,
      feelingMixes: feelingMixes ?? this.feelingMixes,
      quickPicks: quickPicks ?? this.quickPicks,
      quickTiles: quickTiles ?? this.quickTiles,
      dailyMixes: dailyMixes ?? this.dailyMixes,
      decadeMixes: decadeMixes ?? this.decadeMixes,
      homeFilter: homeFilter ?? this.homeFilter,
      activeFeeling: activeFeeling ?? this.activeFeeling,
      isLoading: isLoading ?? this.isLoading,
      error: error,
      appError: appError,
    );
  }
}

/// Unified Home Feed provider orchestrating JioSaavn, YouTube Music, and User Taste recommendations.
/// Implements Stale-While-Revalidate (SWR) with Hive and consolidated single-payload API resolution.
class HomeFeedProvider extends ChangeNotifier {
  static final HomeFeedProvider instance = HomeFeedProvider._internal();
  factory HomeFeedProvider() => instance;
  HomeFeedProvider._internal();

  HomeFeedState _state = const HomeFeedState(isLoading: true);
  HomeFeedState get state => _state;

  String _currentLanguage = 'Tamil';
  String get currentLanguage => _currentLanguage;
  int _feedRequestId = 0;
  bool _isInitialized = false;

  Future<void> init() async {
    if (_isInitialized) return;
    _isInitialized = true;
    _resolveCurrentLanguage();
    // Dynamically react whenever user finishes onboarding or changes preferences
    AuthManager.authNotifier.addListener(_onPreferencesChanged);
    SettingsManager.languagesNotifier.addListener(_onPreferencesChanged);

    // Stale-While-Revalidate:
    // 1. Immediately emit cached Home Feed so Home Screen renders instantly with zero loading spinner
    await _loadCachedFeed(_currentLanguage);

    // 2. Fetch fresh sections in parallel in background, update cache, and notify listeners
    unawaited(_revalidateFeed(_currentLanguage));
  }

  @override
  void dispose() {
    if (_isInitialized) {
      AuthManager.authNotifier.removeListener(_onPreferencesChanged);
      SettingsManager.languagesNotifier.removeListener(_onPreferencesChanged);
      _isInitialized = false;
    }
    super.dispose();
  }

  void _resolveCurrentLanguage() {
    final userLangs = AuthManager.currentUser?.preferredLanguages;
    if (userLangs != null && userLangs.isNotEmpty) {
      _currentLanguage = userLangs.first;
      return;
    }
    final prefLangs = SettingsManager.preferredLanguages;
    if (prefLangs.isNotEmpty) {
      _currentLanguage = prefLangs.first;
    }
  }

  void _onPreferencesChanged() {
    final userLangs = AuthManager.currentUser?.preferredLanguages;
    final topLang = (userLangs != null && userLangs.isNotEmpty)
        ? userLangs.first
        : (SettingsManager.preferredLanguages.isNotEmpty ? SettingsManager.preferredLanguages.first : null);
    if (topLang != null && topLang.isNotEmpty && topLang.toLowerCase() != _currentLanguage.toLowerCase()) {
      _currentLanguage = topLang;
    }
    loadFeed(forceRefresh: true);
  }

  void setLanguage(String lang) {
    if (_currentLanguage == lang) return;
    _currentLanguage = lang;
    loadFeed();
  }

  String get homeFilter => _state.homeFilter;

  /// Current time-of-day phase used to adapt Home section copy and session picks.
  String get timeOfDayPhase {
    final hour = DateTime.now().hour;
    if (hour >= 5 && hour < 12) return 'morning';
    if (hour >= 12 && hour < 17) return 'afternoon';
    if (hour >= 17 && hour < 22) return 'evening';
    return 'night';
  }

  /// Contextual subtitle for the "Start listening" session carousel.
  String get timeOfDaySubtitle {
    switch (timeOfDayPhase) {
      case 'morning':
        return 'Fresh morning picks based on your tastes';
      case 'afternoon':
        return 'Afternoon flow tuned to your listening';
      case 'evening':
        return 'Evening unwind based on your tastes';
      default:
        return 'Late night session for your tastes';
    }
  }

  void setHomeFilter(String filter) {
    final normalized = filter == 'moods' ? 'all' : filter;
    if (_state.homeFilter == normalized) return;
    _state = _state.copyWith(homeFilter: normalized);
    notifyListeners();
  }

  void setActiveFeeling(String feelingId) {
    if (_state.activeFeeling == feelingId) return;
    _state = _state.copyWith(activeFeeling: feelingId);
    notifyListeners();
  }

  Future<void> _loadCachedFeed(String lang) async {
    try {
      final raw = CacheManager.getCachedHomeFeedSync(lang) ?? await CacheManager.getCachedHomeFeed(lang);
      if (raw != null) {
        final madeForYou = _decodeSongList(raw['madeForYou']);
        final trendingMerged = _decodeSongList(raw['trendingMerged'] ?? raw['trending']);
        final youtubeTrending = _decodeSongList(raw['youtubeTrending']);
        final spotifyTop10 = _decodeSongList(raw['spotifyTop10']);
        final newReleases = _decodeSongList(raw['newReleases']);
        final popularArtists = (raw['popularArtists'] as List<dynamic>?)
                ?.map((e) => Map<String, dynamic>.from(e as Map))
                .toList() ??
            [];
        final rawFeaturedAlbums = (raw['featuredAlbums'] as List<dynamic>?)
                ?.map((e) => Map<String, dynamic>.from(e as Map))
                .toList() ??
            [];
        final featuredAlbums = rawFeaturedAlbums.where((a) {
          final count = int.tryParse(a['song_count']?.toString() ?? '0') ?? 2;
          final title = (a['title'] ?? '').toString().toLowerCase();
          return count > 1 && !title.contains('single');
        }).toList();
        final recentHistory = HistoryManager.getRecentSongs();

        HeroShowcase? heroShowcase;
        if (raw['heroShowcase'] is Map) {
          try {
            heroShowcase = HeroShowcase.fromMap(Map<String, dynamic>.from(raw['heroShowcase'] as Map));
          } catch (e) {
      AppLogger.debug('HomeFeedProvider', 'Handled exception: $e');
    }
        }

        final top10Charts = (raw['top10Charts'] as List<dynamic>?)
                ?.map((e) {
                  try {
                    return RankedChartSong.fromMap(Map<String, dynamic>.from(e as Map));
                  } catch (_) {
                    return null;
                  }
                })
                .whereType<RankedChartSong>()
                .toList() ??
            [];

        final feelingMixes = (raw['feelingMixes'] as List<dynamic>?)
                ?.map((e) {
                  try {
                    return FeelingMix.fromMap(Map<String, dynamic>.from(e as Map));
                  } catch (_) {
                    return null;
                  }
                })
                .whereType<FeelingMix>()
                .toList() ??
            [];

        final quickPicks = _decodeSongList(raw['quickPicks']);
        final quickTiles = (raw['quickTiles'] as List<dynamic>?)
                ?.map((e) {
                  try {
                    return HomeQuickTile.fromMap(Map<String, dynamic>.from(e as Map));
                  } catch (_) {
                    return null;
                  }
                })
                .whereType<HomeQuickTile>()
                .toList() ??
            [];

        final dailyMixes = (raw['dailyMixes'] as List<dynamic>?)
                ?.map((e) {
                  try {
                    return DailyMix.fromMap(Map<String, dynamic>.from(e as Map));
                  } catch (_) {
                    return null;
                  }
                })
                .whereType<DailyMix>()
                .toList() ??
            [];

        final decadeMixes = (raw['decadeMixes'] as List<dynamic>?)
                ?.map((e) {
                  try {
                    return DecadeMix.fromMap(Map<String, dynamic>.from(e as Map));
                  } catch (_) {
                    return null;
                  }
                })
                .whereType<DecadeMix>()
                .toList() ??
            [];

        final homeFilter = raw['homeFilter']?.toString() ?? 'all';
        final rememberFeeling = SettingsManager.isHomeRememberFeelingEnabled;
        final savedFeeling = rememberFeeling ? (raw['activeFeeling']?.toString() ?? 'all') : 'all';

        final resolvedQuickTiles = quickTiles.isNotEmpty
            ? quickTiles
            : ClientHomeFeedEngine.instance.generateQuickTiles(
                language: lang,
                dailyMixes: dailyMixes,
                decadeMixes: decadeMixes,
                feedTracks: madeForYou.isNotEmpty ? madeForYou : trendingMerged,
              );

        if (madeForYou.isNotEmpty ||
            trendingMerged.isNotEmpty ||
            youtubeTrending.isNotEmpty ||
            spotifyTop10.isNotEmpty ||
            heroShowcase != null) {
          _state = HomeFeedState(
            madeForYou: madeForYou,
            trendingMerged: trendingMerged,
            youtubeTrending: youtubeTrending,
            spotifyTop10: spotifyTop10,
            newReleases: newReleases,
            popularArtists: popularArtists,
            featuredAlbums: featuredAlbums,
            recentHistory: recentHistory,
            heroShowcase: heroShowcase,
            top10Charts: top10Charts,
            feelingMixes: feelingMixes,
            quickPicks: quickPicks,
            quickTiles: resolvedQuickTiles,
            dailyMixes: dailyMixes,
            decadeMixes: decadeMixes,
            homeFilter: homeFilter,
            activeFeeling: savedFeeling,
            isLoading: false, // Instant cache-first render: no loading spinner
          );
          if (dailyMixes.isNotEmpty) {
            unawaited(RecentContainersManager.hydrateMixContainers(dailyMixes));
          }
          notifyListeners();

          // Silently prewarm top 3 tracks in background for instant sub-second playback
          final topSongs = madeForYou.isNotEmpty ? madeForYou : trendingMerged;
          DefaultStreamResolver.prewarmSongs(topSongs, limit: 3);
        }
      }
    } catch (e) {
      debugPrint('[HomeFeedProvider] SWR cache read error: $e');
    }
  }

  Future<void> _persistFeedToCache(String lang, HomeFeedState feed) async {
    try {
      final cacheData = {
        'madeForYou': feed.madeForYou.map((s) => s.toMap()).toList(),
        'trendingMerged': feed.trendingMerged.map((s) => s.toMap()).toList(),
        'youtubeTrending': feed.youtubeTrending.map((s) => s.toMap()).toList(),
        'spotifyTop10': feed.spotifyTop10.map((s) => s.toMap()).toList(),
        'newReleases': feed.newReleases.map((s) => s.toMap()).toList(),
        'popularArtists': feed.popularArtists,
        'featuredAlbums': feed.featuredAlbums,
        'heroShowcase': feed.heroShowcase?.toMap(),
        'top10Charts': feed.top10Charts.map((r) => r.toMap()).toList(),
        'feelingMixes': feed.feelingMixes.map((f) => f.toMap()).toList(),
        'quickPicks': feed.quickPicks.map((s) => s.toMap()).toList(),
        'quickTiles': feed.quickTiles.map((t) => t.toMap()).toList(),
        'dailyMixes': feed.dailyMixes.map((m) => m.toMap()).toList(),
        'decadeMixes': feed.decadeMixes.map((d) => d.toMap()).toList(),
        'homeFilter': feed.homeFilter,
        'activeFeeling': feed.activeFeeling,
        'cached_at': DateTime.now().millisecondsSinceEpoch,
      };
      await CacheManager.saveCachedHomeFeed(lang, cacheData);
    } catch (e) {
      debugPrint('[HomeFeedProvider] SWR cache write error: $e');
    }
  }

  static List<Song> _decodeSongList(dynamic rawList) {
    if (rawList is! List) return [];
    final List<Song> songs = [];
    for (final item in rawList) {
      if (item is Map) {
        try {
          songs.add(Song.fromMap(Map<String, dynamic>.from(item)));
        } catch (e) {
      AppLogger.debug('HomeFeedProvider', 'Handled exception: $e');
    }
      }
    }
    return songs;
  }

  /// Strictly purges cross-language leaks according to the user's preferred languages
  /// and the active feed language, guaranteeing multi-language parity.
  List<Song> _filterCrossLanguageLeaks(List<Song> songs, String primaryLang) {
    final cleanPrimary = primaryLang.toLowerCase().trim();
    final userLangs = SettingsManager.preferredLanguages.map((l) => l.toLowerCase().trim()).toSet();
    userLangs.add(cleanPrimary);

    return songs.where((song) {
      final sLang = song.language?.toLowerCase().trim() ?? '';
      if (sLang.isNotEmpty && !userLangs.contains(sLang) && sLang != 'english') {
        return false;
      }
      return !SongRepository.isLanguageMismatch(song, cleanPrimary);
    }).toList();
  }

  /// Enforces authentic artist profile avatars, prioritizes verified portraits,
  /// queries Spotify API when needed, and strictly rejects song/album cover art.
  static Future<List<Map<String, dynamic>>> _enrichPopularArtists(
    List<Map<String, dynamic>> rawList,
    String language,
  ) async {
    final normLang = language.toLowerCase().trim();
    var filtered = List<Map<String, dynamic>>.from(rawList);

    // Filter out non-genuine channels/labels and mismatched scripts
    filtered = filtered.where((a) {
      final name = a['name']?.toString() ?? '';
      if (!ArtistSanitizer.isGenuineArtist(a) || !ArtistSanitizer.isGenuineArtist(name)) {
        return false;
      }
      final dummySong = Song(id: '', title: name, artist: name, album: '', coverUrl: '');
      return !SongRepository.isLanguageMismatch(dummySong, normLang);
    }).toList();

    // Deduplicate canonical artist variants (e.g. "A.R. Rahman" vs "A. R. Rahman")
    final List<Map<String, dynamic>> dedupedArtists = [];
    for (final art in filtered) {
      final name = art['name']?.toString() ?? '';
      if (name.isEmpty) continue;
      if (!dedupedArtists.any((existing) =>
          ArtistSanitizer.areSameOrVariantArtists(existing['name']?.toString() ?? '', name))) {
        dedupedArtists.add(art);
      }
    }
    filtered = dedupedArtists;

    // Ensure Artist cards use the fetched artist profile image, never the song's cover image.
    final enriched = await Future.wait(filtered.map((art) async {
      final name = Song.sanitize(art['name']?.toString() ?? 'Artist');
      var img = art['image']?.toString() ?? art['cover_url']?.toString() ?? '';

      // Check if image is a song/album cover (contains /albums/ or /songs/ or saavn numeric path without /artists/)
      final isSongCover = img.contains('/albums/') ||
          img.contains('/songs/') ||
          (img.contains('c.saavncdn.com') && !img.contains('/artists/'));

      final verified = SongRepository.getVerifiedAvatar(name);
      if (verified.isNotEmpty) {
        img = verified;
      } else if (isSongCover || img.isEmpty) {
        try {
          final liveImg = await SaavnClient.getArtistImage(name)
              .timeout(const Duration(seconds: 3), onTimeout: () => null);
          if (liveImg != null && liveImg.isNotEmpty) {
            img = liveImg;
          } else {
            final fetched = await SpotifyImportService.getArtistProfileImage(name)
                .timeout(const Duration(seconds: 3), onTimeout: () => null);
            if (fetched != null && fetched.isNotEmpty) {
              img = fetched;
            } else if (isSongCover) {
              img = '';
            }
          }
        } catch (_) {
          if (isSongCover) img = '';
        }
      }

      return {
        ...art,
        'name': name,
        'image': img,
      };
    }));

    // Drop any unverified artist that still lacks a real portrait (prevents mic/camera icons)
    return enriched.where((art) {
      final name = art['name']?.toString() ?? '';
      final img = art['image']?.toString() ?? '';
      return ArtistSanitizer.isVerifiedOrGenuineArtistEntry(
        {'name': name, 'image': img, ...art},
        isKnownVerified: SongRepository.isArtistVerified(name),
      );
    }).toList();
  }

  /// Loads feed applying Stale-While-Revalidate (SWR):
  /// 1. Instantly renders local cached feed on cold launch
  /// 2. Fetches fresh Home sections in parallel in the background
  /// 3. Updates cache, notifies listeners, and silently prewarms top audio streams
  Future<void> loadFeed({bool forceRefresh = false}) async {
    final lang = _currentLanguage;

    // SWR Step 1: Render cached state instantly if available
    if (!forceRefresh && _state.isEmpty) {
      await _loadCachedFeed(lang);
    } else if (forceRefresh) {
      _state = _state.copyWith(isLoading: true, error: null);
      notifyListeners();
    }

    await _revalidateFeed(lang);
  }

  /// Background revalidation of fresh Home Feed sections
  Future<void> _revalidateFeed(String lang) async {
    final reqId = ++_feedRequestId;
    bool isStale() => reqId != _feedRequestId || lang != _currentLanguage;
    try {
      await DefaultStreamResolver.waitForIdleResolution();
      if (isStale()) return;
      // Parallel fetch for flagship editorial showcase, top 10 ranked chart, feeling mixes, and quick picks
      final extraFutures = Future.wait([
        SongRepository.getFlagshipShowcase(
          language: lang,
          heroMode: SettingsManager.homeHeroBannerMode,
        ),
        SongRepository.getTop10RankedCharts(language: lang),
        SongRepository.getFeelingMixes(language: lang),
        SongRepository.getQuickPicks(language: lang),
        ClientHomeFeedEngine.instance.generateDailyMixes(language: lang),
        ClientHomeFeedEngine.instance.generateDecadeMixes(language: lang),
      ]);

      // SWR Step 2: Consolidated single-payload API request with 3s timeout so sleeping server never delays
      Map<String, dynamic>? unifiedFeed;
      try {
        unifiedFeed = await ApiClient.getHomeFeed(lang).timeout(const Duration(seconds: 3));
      } catch (e) {
      AppLogger.debug('HomeFeedProvider', 'Handled exception: $e');
    }

      final extra = await extraFutures;
      if (isStale()) return;
      final heroShowcase = extra[0] as HeroShowcase;
      final top10Charts = extra[1] as List<RankedChartSong>;
      final feelingMixes = extra[2] as List<FeelingMix>;
      final quickPicks = extra[3] as List<Song>;
      final freshDailyMixes = extra[4] as List<DailyMix>;
      final freshDecadeMixes = extra[5] as List<DecadeMix>;

      if (unifiedFeed != null &&
          (unifiedFeed['madeForYou'] is List || unifiedFeed['trending'] is List)) {
        final localMadeForYou = await SongRepository.getMadeForYou(language: lang);
        final serverMadeForYou = SongRepository.filterByLanguage(_decodeSongList(unifiedFeed['madeForYou']), lang);
        final madeForYou = _filterCrossLanguageLeaks(
          localMadeForYou.isNotEmpty ? localMadeForYou : serverMadeForYou,
          lang,
        );
        final trending = _filterCrossLanguageLeaks(
          SongRepository.filterByLanguage(_decodeSongList(unifiedFeed['trendingMerged'] ?? unifiedFeed['trending']), lang),
          lang,
        );
        var youtubeTrending = _filterCrossLanguageLeaks(
          SongRepository.filterByLanguage(_decodeSongList(unifiedFeed['youtubeTrending']), lang),
          lang,
        );
        if (youtubeTrending.isEmpty) {
          try {
            youtubeTrending = _filterCrossLanguageLeaks(
              await YouTubeClient.getTrendingTracks(language: lang, limit: 15),
              lang,
            );
          } catch (e) {
      AppLogger.debug('HomeFeedProvider', 'Handled exception: $e');
    }
        }

        // Spotify Top 10 Hits (capped at 3s)
        List<Song> spotifyTop10 = [];
        try {
          final spTracks = await SpotifyImportService.getTop10Hits(lang)
              .timeout(const Duration(seconds: 3), onTimeout: () => <TrackEntity>[]);
          spotifyTop10 = _filterCrossLanguageLeaks(
            SongRepository.filterByLanguage(spTracks.map((t) => t.toSong()).toList(), lang),
            lang,
          );
        } catch (e) {
      AppLogger.debug('HomeFeedProvider', 'Handled exception: $e');
    }

        final newReleases = _filterCrossLanguageLeaks(
          SongRepository.filterByLanguage(_decodeSongList(unifiedFeed['newReleases']), lang),
          lang,
        );
        final rawPopularArtists = (unifiedFeed['popularArtists'] as List<dynamic>?)
                ?.map((e) => Map<String, dynamic>.from(e as Map))
                .toList() ??
            [];
        final popularArtists = await _enrichPopularArtists(rawPopularArtists, lang);

        final rawFeaturedAlbums = (unifiedFeed['featuredAlbums'] as List<dynamic>?)
                ?.map((e) => Map<String, dynamic>.from(e as Map))
                .toList() ??
            [];
        // Strictly exclude single-song albums (song_count <= 1) from Home Page
        final featuredAlbums = rawFeaturedAlbums.where((a) {
          final count = int.tryParse(a['song_count']?.toString() ?? '0') ??
              (a['songs'] is List ? (a['songs'] as List).length : 2);
          final title = (a['title'] ?? '').toString().toLowerCase();
          return count > 1 && !title.contains('single');
        }).toList();

        final recentHistory = HistoryManager.getRecentSongs();

        final unifiedQuickTiles = ClientHomeFeedEngine.instance.generateQuickTiles(
          language: lang,
          dailyMixes: freshDailyMixes.isNotEmpty ? freshDailyMixes : _state.dailyMixes,
          decadeMixes: freshDecadeMixes.isNotEmpty ? freshDecadeMixes : _state.decadeMixes,
          feedTracks: trending.isNotEmpty ? trending : madeForYou,
        );

        if (isStale()) return;
        _state = HomeFeedState(
          madeForYou: SongRepository.ensureDistinctCovers(SongRepository.deduplicateSongs(madeForYou)),
          trendingMerged: SongRepository.ensureDistinctCovers(SongRepository.deduplicateSongs(trending)),
          youtubeTrending: SongRepository.ensureDistinctCovers(SongRepository.deduplicateSongs(youtubeTrending)),
          spotifyTop10: SongRepository.ensureDistinctCovers(SongRepository.deduplicateSongs(spotifyTop10)),
          newReleases: SongRepository.ensureDistinctCovers(SongRepository.deduplicateSongs(newReleases)),
          popularArtists: popularArtists,
          featuredAlbums: featuredAlbums,
          recentHistory: recentHistory,
          heroShowcase: heroShowcase.tracks.isNotEmpty ? heroShowcase : _state.heroShowcase,
          top10Charts: top10Charts.isNotEmpty ? top10Charts : _state.top10Charts,
          feelingMixes: feelingMixes.isNotEmpty ? feelingMixes : _state.feelingMixes,
          quickPicks: quickPicks.isNotEmpty ? quickPicks : _state.quickPicks,
          quickTiles: unifiedQuickTiles,
          dailyMixes: freshDailyMixes.isNotEmpty ? freshDailyMixes : _state.dailyMixes,
          decadeMixes: freshDecadeMixes.isNotEmpty ? freshDecadeMixes : _state.decadeMixes,
          homeFilter: _state.homeFilter,
          activeFeeling: _state.activeFeeling,
          isLoading: false,
        );
        _persistFeedToCache(lang, _state);
        if (_state.dailyMixes.isNotEmpty) {
          unawaited(RecentContainersManager.hydrateMixContainers(_state.dailyMixes));
        }
        notifyListeners();

        // Silently prewarm top 3 tracks in background for instant playback
        final topSongs = _state.madeForYou.isNotEmpty ? _state.madeForYou : _state.trendingMerged;
        DefaultStreamResolver.prewarmSongs(topSongs, limit: 3);
        return;
      }

      // SWR Fallback: Parallel repository fetching with 3s timeout on Spotify
      final results = await Future.wait([
        SongRepository.getTrendingMerged(language: lang),
        SongRepository.getMadeForYou(language: lang),
        SongRepository.getNewReleases(language: lang),
        SongRepository.getPopularArtists(language: lang),
        SaavnClient.searchAlbums('$lang Top Hits', limit: 12, language: lang),
        YouTubeClient.getTrendingTracks(language: lang, limit: 15),
        SpotifyImportService.getTop10Hits(lang)
            .timeout(const Duration(seconds: 3), onTimeout: () => <TrackEntity>[])
            .catchError((_) => <TrackEntity>[]),
      ]);
      if (isStale()) return;

      final trendingMerged = _filterCrossLanguageLeaks(results[0] as List<Song>, lang);
      final madeForYou = _filterCrossLanguageLeaks(results[1] as List<Song>, lang);
      final newReleases = _filterCrossLanguageLeaks(results[2] as List<Song>, lang);
      final rawPopularArtists = results[3] as List<Map<String, dynamic>>;
      final popularArtists = await _enrichPopularArtists(rawPopularArtists, lang);
      final rawFeaturedAlbums = results[4] as List<Map<String, dynamic>>;
      // Strictly exclude single-song albums (song_count <= 1)
      final featuredAlbums = rawFeaturedAlbums.where((a) {
        final count = int.tryParse(a['song_count']?.toString() ?? '0') ?? 2;
        final title = (a['title'] ?? '').toString().toLowerCase();
        return count > 1 && !title.contains('single');
      }).toList();
      final ytTrending = _filterCrossLanguageLeaks(results[5] as List<Song>, lang);
      final spTracks = results[6] as List<TrackEntity>;
      final spotifyTop10 = _filterCrossLanguageLeaks(
        SongRepository.filterByLanguage(spTracks.map((t) => t.toSong()).toList(), lang),
        lang,
      );
      final recentHistory = HistoryManager.getRecentSongs();

      final hasFreshData = madeForYou.isNotEmpty ||
          trendingMerged.isNotEmpty ||
          ytTrending.isNotEmpty ||
          spotifyTop10.isNotEmpty ||
          newReleases.isNotEmpty ||
          heroShowcase.tracks.isNotEmpty;

      if (isStale()) return;
      if (hasFreshData || _state.isEmpty) {
        final fallbackQuickTiles = ClientHomeFeedEngine.instance.generateQuickTiles(
          language: lang,
          dailyMixes: freshDailyMixes.isNotEmpty ? freshDailyMixes : _state.dailyMixes,
          decadeMixes: freshDecadeMixes.isNotEmpty ? freshDecadeMixes : _state.decadeMixes,
          feedTracks: trendingMerged.isNotEmpty ? trendingMerged : madeForYou,
        );

        _state = HomeFeedState(
          madeForYou: madeForYou.isNotEmpty ? madeForYou : _state.madeForYou,
          trendingMerged: trendingMerged.isNotEmpty ? trendingMerged : _state.trendingMerged,
          youtubeTrending: ytTrending.isNotEmpty ? ytTrending : _state.youtubeTrending,
          spotifyTop10: spotifyTop10.isNotEmpty ? spotifyTop10 : _state.spotifyTop10,
          newReleases: newReleases.isNotEmpty ? newReleases : _state.newReleases,
          popularArtists: popularArtists.isNotEmpty ? popularArtists : _state.popularArtists,
          featuredAlbums: featuredAlbums.isNotEmpty ? featuredAlbums : _state.featuredAlbums,
          recentHistory: recentHistory.isNotEmpty ? recentHistory : _state.recentHistory,
          heroShowcase: heroShowcase.tracks.isNotEmpty ? heroShowcase : _state.heroShowcase,
          top10Charts: top10Charts.isNotEmpty ? top10Charts : _state.top10Charts,
          feelingMixes: feelingMixes.isNotEmpty ? feelingMixes : _state.feelingMixes,
          quickPicks: quickPicks.isNotEmpty ? quickPicks : _state.quickPicks,
          quickTiles: fallbackQuickTiles,
          dailyMixes: freshDailyMixes.isNotEmpty ? freshDailyMixes : _state.dailyMixes,
          decadeMixes: freshDecadeMixes.isNotEmpty ? freshDecadeMixes : _state.decadeMixes,
          homeFilter: _state.homeFilter,
          activeFeeling: _state.activeFeeling,
          isLoading: false,
        );
        if (hasFreshData) {
          _persistFeedToCache(lang, _state);
        }
        if (_state.dailyMixes.isNotEmpty) {
          unawaited(RecentContainersManager.hydrateMixContainers(_state.dailyMixes));
        }
      } else {
        _state = _state.copyWith(isLoading: false);
      }
      notifyListeners();

      // Silently prewarm top 3 tracks in background for instant playback
      final topSongs = _state.madeForYou.isNotEmpty ? _state.madeForYou : _state.trendingMerged;
      DefaultStreamResolver.prewarmSongs(topSongs, limit: 3);
    } catch (e, stack) {
      if (isStale()) return;
      final appErr = ErrorHandler.resolve(e, stackTrace: stack, context: 'HomeFeedProvider.loadFeed');
      if (_state.isEmpty) {
        _state = _state.copyWith(
          isLoading: false,
          error: appErr.userMessage,
          appError: appErr,
        );
      } else {
        _state = _state.copyWith(isLoading: false);
      }
      notifyListeners();
    }
  }
}

