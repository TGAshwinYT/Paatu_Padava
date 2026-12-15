import 'dart:math';
import '../../core/dsa/bloom_filter.dart';
import '../../logic/language_detector.dart';
import '../../logic/markov_cosine_radio_strategy.dart';
import '../../logic/next_track_strategy.dart';
import '../../logic/track_quality_filter.dart';
import '../../domain/models/song.dart';
import '../platform/app_logger.dart';
import '../storage/blacklist_manager.dart';
import '../storage/download_manager.dart';
import '../storage/favorites_manager.dart';
import '../storage/history_manager.dart';
import 'queue_cooldown_manager.dart';
import '../network/saavn_client.dart';
import '../storage/settings_manager.dart';
import '../youtube_client.dart';
import '../storage/catalog_database.dart';

class RadioEngine {
  static const Map<String, String> composerAliasMap = {
    'a r rahman': 'ar_rahman',
    'ar rahman': 'ar_rahman',
    'anirudh': 'anirudh_ravichander',
    'anirudh ravichander': 'anirudh_ravichander',
    'yuvan': 'yuvan_shankar_raja',
    'yuvan shankar raja': 'yuvan_shankar_raja',
    'harris jayaraj': 'harris_jayaraj',
    'ilaiyaraaja': 'ilayaraja',
    'ilayaraja': 'ilayaraja',
    'santhosh narayanan': 'santhosh_narayanan',
    'gv prakash': 'gv_prakash',
    'gv prakash kumar': 'gv_prakash',
    'g v prakash kumar': 'gv_prakash',
    'd imman': 'd_imman',
    'imman': 'd_imman',
    'deva': 'deva',
    'vidyasagar': 'vidyasagar',
    'keeravaani': 'mm_keeravaani',
    'm m keeravaani': 'mm_keeravaani',
    'mm keeravaani': 'mm_keeravaani',
    'pritam': 'pritam',
    'vishal shekhar': 'vishal_shekhar',
    'ajay atul': 'ajay_atul',
    'amit trivedi': 'amit_trivedi',
    'hiphop tamizha': 'hiphop_tamizha',
    'ghibran': 'ghibran',
    'sam cs': 'sam_cs',
    'thaman': 'thaman_s',
    'thaman s': 'thaman_s',
    'devi sri prasad': 'devi_sri_prasad',
    'dsp': 'devi_sri_prasad',
    'sushin shyam': 'sushin_shyam',
    'shaan rahman': 'shaan_rahman',
    'deepak dev': 'deepak_dev',
    'bijibal': 'bijibal',
    'jassie gift': 'jassie_gift',
    'm s viswanathan': 'ms_viswanathan',
    'ms viswanathan': 'ms_viswanathan',
    'kv mahadevan': 'kv_mahadevan',
    'k v mahadevan': 'kv_mahadevan',
    'ravichandran': 'ravichandran',
    'siddharth vipin': 'siddharth_vipin',
    'justin prabhakaran': 'justin_prabhakaran',
    'leon james': 'leon_james',
    'dhibu ninan thomas': 'dhibu_ninan_thomas',
    'sean roldan': 'sean_roldan',
    'sachin jigar': 'sachin_jigar',
    'meet bros': 'meet_bros',
    'shankar ehsaan loy': 'shankar_ehsaan_loy',
    'himesh reshammiya': 'himesh_reshammiya',
    'anu malik': 'anu_malik',
    'mithoon': 'mithoon',
    'jakes bejoy': 'jakes_bejoy',
    'hesham abdul wahab': 'hesham_abdul_wahab',
    'govind vasantha': 'govind_vasantha',
  };

  static Set<String> get knownMusicDirectors => composerAliasMap.keys.toSet();

  /// Extracts the 4-digit release year from album or title metadata if available.
  static int? extractReleaseYear(Song song) {
    final match = RegExp(r'\b(19\d\d|20\d\d)\b').firstMatch('${song.album} ${song.title}');
    if (match != null) {
      return int.tryParse(match.group(1)!);
    }
    return null;
  }

  /// Extracts canonical composer identifiers from [s.composer] and known directors in [s.artist].
  static Set<String> extractCanonicalComposers(Song s) {
    final result = <String>{};
    final splitRegex = RegExp(r'[,&/|;]|\bfeat\.?\b|\bft\.?\b|\bwith\b');

    if (s.composer != null && s.composer!.trim().isNotEmpty) {
      for (final raw in s.composer!.toLowerCase().split(splitRegex)) {
        final norm = QueueCooldownManager.normalizeArtistKey(raw);
        if (norm.isNotEmpty) {
          result.add(composerAliasMap[norm] ?? norm);
        }
      }
    }

    final artistRaw = '${s.artist}, ${s.primaryArtist}';
    for (final raw in artistRaw.toLowerCase().split(splitRegex)) {
      final norm = QueueCooldownManager.normalizeArtistKey(raw);
      if (norm.isEmpty) continue;
      final canonical = composerAliasMap[norm];
      if (canonical != null) {
        result.add(canonical);
      }
    }
    return result;
  }

  /// Determines if two songs share a music director or composer.
  static bool isSharedMusicDirectorOrComposer(Song a, Song b) {
    final composersA = extractCanonicalComposers(a);
    final composersB = extractCanonicalComposers(b);
    return composersA.intersection(composersB).isNotEmpty;
  }

  /// 1. CANDIDATE GENERATION:
  /// Generates a session-aware candidate pool (~40 tracks):
  /// - Source A (60% ~ 24 tracks): YT Music "Up Next" / Automix API (InnerTube `next` endpoint with `videoId` + `RDAMVM`)
  /// - Source B (30% ~ 12 tracks): JioSaavn `reco.getreco` by `pid`
  /// - Source C (10% ~ 4 tracks): Local History & Markov-Cosine vector similarity
  static Future<List<Song>> generateCandidatePool({
    required Song seedSong,
    String? targetLanguage,
    List<Song> history = const [],
    int totalCount = 40,
  }) async {
    final prefLangs = SettingsManager.preferredLanguages;
    final targetLang = (targetLanguage != null && targetLanguage.isNotEmpty)
        ? targetLanguage.toLowerCase().trim()
        : (seedSong.language != null && seedSong.language!.isNotEmpty)
            ? seedSong.language!.toLowerCase().trim()
            : (prefLangs.firstOrNull ?? 'tamil').toLowerCase().trim();

    final ytLimit = (totalCount * 0.60).round(); // ~24
    final saavnLimit = (totalCount * 0.30).round(); // ~12
    final localLimit = max(1, totalCount - ytLimit - saavnLimit); // ~4

    final results = await Future.wait([
      // Source A (60%): YT Music "Up Next" / Automix API
      () async {
        try {
          final ytId = (seedSong.source == 'youtube' && seedSong.id.length == 11) ? seedSong.id : null;
          List<Song> tracks = [];
          if (ytId != null) {
            tracks = await YouTubeClient.getUpNextAutomix(ytId, limit: ytLimit);
          }
          if (tracks.isEmpty) {
            tracks = await YouTubeClient.getRadioTracks(seedSong, limit: ytLimit);
          }
          return tracks;
        } catch (e) {
          AppLogger.log('RadioEngine', 'Source A (YouTube Automix) fallback: $e');
          return <Song>[];
        }
      }(),

      // Source B (30%): JioSaavn reco.getreco by pid
      () async {
        try {
          return await SaavnClient.getRelatedSongs(seedSong.id, language: targetLang);
        } catch (e) {
          AppLogger.log('RadioEngine', 'Source B (JioSaavn Reco) fallback: $e');
          return <Song>[];
        }
      }(),

      // Source C (10%): Local History & Markov-Cosine vector similarity
      () async {
        try {
          final pool = <Song>[];
          if (history.isNotEmpty) {
            pool.addAll(history);
          } else {
            try {
              pool.addAll(HistoryManager.getHistory());
            } catch (e) {
      AppLogger.debug('RadioEngine', 'Handled exception: $e');
    }
            try {
              pool.addAll(FavoritesManager.getFavorites());
            } catch (e) {
      AppLogger.debug('RadioEngine', 'Handled exception: $e');
    }
            try {
              pool.addAll(DownloadManager.getDownloadedSongs());
            } catch (e) {
      AppLogger.debug('RadioEngine', 'Handled exception: $e');
    }
          }

          if (pool.isEmpty) return <Song>[];

          final scored = <MapEntry<double, Song>>[];
          final seenKeys = <String>{seedSong.canonicalBaseKey, seedSong.id};

          for (final s in pool) {
            if (s.title.trim().isEmpty) continue;
            final key = s.canonicalBaseKey;
            if (seenKeys.contains(key) || seenKeys.contains(s.id)) continue;
            if (s.isSameSongOrDub(seedSong)) continue;

            final vector = SongFeatureVector.extractRelative(seedSong, s);
            final score = vector.compositeVectorScore;
            seenKeys.add(key);
            scored.add(MapEntry(score, s.copyWith(isSmartRecommended: true)));
          }

          scored.sort((a, b) => b.key.compareTo(a.key));
          return scored.take(localLimit).map((e) => e.value).toList();
        } catch (e) {
          AppLogger.log('RadioEngine', 'Source C (Markov-Cosine Local) fallback: $e');
          return <Song>[];
        }
      }(),
    ]);

    final ytTracks = results[0];
    final saavnTracks = results[1];
    final localTracks = results[2];

    // Interleave candidates according to 3:2:1 ratio
    final List<Song> combined = [];
    int yIdx = 0;
    int sIdx = 0;
    int lIdx = 0;

    while (yIdx < ytTracks.length || sIdx < saavnTracks.length || lIdx < localTracks.length) {
      for (int i = 0; i < 3 && yIdx < ytTracks.length; i++) {
        combined.add(ytTracks[yIdx++]);
      }
      for (int i = 0; i < 2 && sIdx < saavnTracks.length; i++) {
        combined.add(saavnTracks[sIdx++]);
      }
      for (int i = 0; i < 1 && lIdx < localTracks.length; i++) {
        combined.add(localTracks[lIdx++]);
      }
    }

    return combined;
  }

  /// 2. HARD FILTERING:
  /// Prunes invalid or repetitive candidates based on:
  /// - BloomFilter check against last 50 songs in history, queue, and seed
  /// - QueueCooldownManager (last 75 tracks rolling cooldown)
  /// - TrackQualityFilter (drops < 60s or > 600s / 10m, mixes, compilations, streams)
  /// - Strict target language match (drops language mismatches)
  /// - Anti-cross-language dubs against seed song, queue, and previously accepted candidates
  static List<Song> applyHardFiltering({
    required Song seedSong,
    required List<Song> candidates,
    List<Song> queue = const [],
    List<Song> history = const [],
    String? targetLanguage,
  }) {
    final targetLang = (targetLanguage != null && targetLanguage.isNotEmpty)
        ? targetLanguage.toLowerCase().trim()
        : (seedSong.language != null && seedSong.language!.isNotEmpty)
            ? seedSong.language!.toLowerCase().trim()
            : null;

    final bloom = BloomFilter(expectedElements: 200);
    final Set<String> fastExclusions = {};

    void addExclusion(Song s) {
      bloom.add(s.id);
      fastExclusions.add(s.id);
      if (s.canonicalBaseKey.isNotEmpty) {
        bloom.add(s.canonicalBaseKey);
        fastExclusions.add(s.canonicalBaseKey);
      }
      if (s.cleanTitleKey.isNotEmpty) {
        bloom.add(s.cleanTitleKey);
        fastExclusions.add(s.cleanTitleKey);
      }
    }

    addExclusion(seedSong);
    for (final q in queue) {
      addExclusion(q);
    }
    final recentHistory = history.length > 50 ? history.sublist(history.length - 50) : history;
    for (final h in recentHistory) {
      addExclusion(h);
    }

    final List<Song> accepted = [];
    final Set<String> seenKeys = {};

    for (final c in candidates) {
      if (c.title.trim().isEmpty) continue;
      if (BlacklistManager.isBlacklisted(c)) continue;
      final id = c.id;
      final baseKey = c.canonicalBaseKey;
      final titleKey = c.cleanTitleKey;

      // 1. BloomFilter + Fast Exclusions check (last 50 history + queue + seed)
      if (fastExclusions.contains(id) ||
          fastExclusions.contains(baseKey) ||
          (titleKey.isNotEmpty && fastExclusions.contains(titleKey)) ||
          bloom.contains(id) ||
          bloom.contains(baseKey)) {
        continue;
      }

      // 2. QueueCooldownManager (last 75 songs cooldown buffer)
      if (QueueCooldownManager.isCoolingDown(c)) {
        continue;
      }

      // 3. TrackQualityFilter: drop < 60s or > 600s / 10m, streams, and mixes
      if (c.duration > 0 && (c.duration < 60 || c.duration > 600)) {
        continue;
      }
      if (!TrackQualityFilter.shouldKeep(title: c.title, durationSec: c.duration, allowUnknownDuration: false)) {
        continue;
      }

      // 4. Target language lockdown
      if (targetLang != null && targetLang.isNotEmpty) {
        if (!LanguageDetector.isLanguageCompatible(c, targetLang)) {
          continue;
        }
      }

      // 5. Devotional quarantine: If seed track is not devotional, exclude devotional chant tracks
      final seedIsDevotional = TrackQualityFilter.isDevotionalSong(seedSong);
      if (!seedIsDevotional && TrackQualityFilter.isDevotionalSong(c)) {
        continue;
      }

      // 6. Anti-cross-language dub check against seed, queue, and accepted candidates
      if (c.isSameSongOrDub(seedSong)) continue;
      if (queue.any((q) => c.isSameSongOrDub(q))) continue;
      if (accepted.any((a) => c.isSameSongOrDub(a))) continue;

      // 7. Local accepted seen keys deduplication
      if (seenKeys.contains(id) || seenKeys.contains(baseKey) || (titleKey.isNotEmpty && seenKeys.contains(titleKey))) {
        continue;
      }

      seenKeys.add(id);
      seenKeys.add(baseKey);
      if (titleKey.isNotEmpty) seenKeys.add(titleKey);

      accepted.add(c.copyWith(
        isSmartRecommended: true,
      ));
    }

    return accepted;
  }

  /// 3. SESSION-AWARE SCORING & DIVERSITY RE-RANKING:
  /// Scores candidates using session-aware features:
  /// - Multi-dimensional base vector similarity (artist, language, era, duration, token overlap)
  /// - Era proximity boost: +0.25 if candidate release year is within ±4 years of seed
  /// - Music Director / Composer boost: +0.30 if seed and candidate share a composer
  /// - Language match boost: +0.20 if same language
  /// - Anti-fatigue penalty: -0.50 if candidate's primary artist played in the last 2 songs
  static List<Song> scoreAndReRankCandidates({
    required Song seedSong,
    required List<Song> candidates,
    List<Song> history = const [],
    List<String> lastPlayedArtists = const [],
  }) {
    if (candidates.isEmpty) return [];

    final seedYear = extractReleaseYear(seedSong);
    final seedLang = seedSong.language?.toLowerCase().trim();

    final recentArtists = lastPlayedArtists.isNotEmpty
        ? lastPlayedArtists.map((a) => QueueCooldownManager.normalizeArtistKey(a)).toSet()
        : QueueCooldownManager.getRecentArtists(window: 2).map((a) => QueueCooldownManager.normalizeArtistKey(a)).toSet();

    final scored = <MapEntry<double, Song>>[];

    for (final c in candidates) {
      final vector = SongFeatureVector.extractRelative(seedSong, c);
      double score = vector.compositeVectorScore;

      // 1. Era proximity boost (±4 years)
      final cYear = extractReleaseYear(c);
      if (seedYear != null && cYear != null && (seedYear - cYear).abs() <= 4) {
        score += 0.25;
      }

      // 2. Music Director / Composer boost
      if (isSharedMusicDirectorOrComposer(seedSong, c)) {
        score += 0.30;
      }

      // 3. Language match boost
      if (seedLang != null && c.language != null && seedLang == c.language!.toLowerCase().trim()) {
        score += 0.20;
      }

      // 4. Anti-fatigue penalty: -0.50 if same artist played in the last 2 songs
      final cArtist = QueueCooldownManager.normalizeArtistKey(c.primaryArtist);
      if (cArtist.isNotEmpty && recentArtists.contains(cArtist)) {
        score -= 0.50;
      }

      scored.add(MapEntry(score, c));
    }

    scored.sort((a, b) => b.key.compareTo(a.key));
    return scored.map((e) => e.value).toList();
  }

  /// Builds a curated 50-track discovery radio mix based on a seed song.
  /// Combines YouTube Music's native automix graph (genre-aligned RDAMVM graph traversal),
  /// JioSaavn unthrottled 320kbps recommendations, artist top hits, contextual recommendations,
  /// and regional trending tracks while enforcing artist diversity, strict language lockdown,
  /// and anti-cross-language dub deduplication.
  static Future<List<Song>> buildSongRadio(Song seedSong, {int limit = 50}) async {
    final prefLangs = SettingsManager.preferredLanguages;
    final targetLang = (seedSong.language != null && seedSong.language!.isNotEmpty)
        ? seedSong.language!.toLowerCase()
        : (prefLangs.firstOrNull ?? 'tamil').toLowerCase();

    // 1. Candidate Generation (~40-50 tracks)
    final candidatePool = await generateCandidatePool(
      seedSong: seedSong,
      targetLanguage: targetLang,
      totalCount: max(40, limit),
    );

    // If pool is shallow, supplement with genuine catalog tracks by the same artist/composer
    if (candidatePool.length < limit) {
      try {
        final artistSongs = await CatalogDatabase.getSongsByArtist(seedSong.primaryArtist);
        candidatePool.addAll(artistSongs);
      } catch (e) {
      AppLogger.debug('RadioEngine', 'Handled exception: $e');
    }
      if (candidatePool.length < limit) {
        try {
          final query = '${seedSong.primaryArtist} $targetLang';
          final sRes = await SaavnClient.search(query, limit: 12, language: targetLang);
          candidatePool.addAll(sRes);
        } catch (e) {
      AppLogger.debug('RadioEngine', 'Handled exception: $e');
    }
      }
    }

    // 2. Hard Filtering
    final filtered = applyHardFiltering(
      seedSong: seedSong,
      candidates: candidatePool,
      targetLanguage: targetLang,
    );

    // 3. Session-Aware Scoring & Diversity Re-Ranking
    final ranked = scoreAndReRankCandidates(
      seedSong: seedSong,
      candidates: filtered,
    );

    // 4. Enforce Artist Dispersion & Zero Back-to-Back Duplicates
    final shaped = enforceArtistDispersionAndNoBackToBack(
      ranked,
      seedArtist: seedSong.primaryArtist,
      count: limit - 1,
    );

    return [seedSong, ...shaped];
  }

  /// Pure filtering and diversity shaping logic (Backward-compatible helper)
  static List<Song> shapeRadioQueue({
    required Song seedSong,
    required List<Song> candidatePool,
    String? targetLanguage,
    int limit = 50,
  }) {
    final targetLang = (targetLanguage != null && targetLanguage.isNotEmpty)
        ? targetLanguage.toLowerCase()
        : (seedSong.language?.toLowerCase().trim().isNotEmpty == true
            ? seedSong.language!.toLowerCase().trim()
            : (SettingsManager.sameLanguageLock
                ? LanguageDetector.inferSongLanguage(seedSong)
                : null));

    final filtered = applyHardFiltering(
      seedSong: seedSong,
      candidates: candidatePool,
      targetLanguage: targetLang,
    );

    final ranked = scoreAndReRankCandidates(
      seedSong: seedSong,
      candidates: filtered,
    );

    final shaped = enforceArtistDispersionAndNoBackToBack(
      ranked,
      seedArtist: seedSong.primaryArtist,
      count: limit - 1,
    );

    return [seedSong, ...shaped];
  }
}
