part of 'song_repository.dart';

Future<List<Map<String, dynamic>>> _getPopularArtistsImpl({required String language}) async {
  final isTamil = language.toLowerCase().trim() == 'tamil';

  try {
    // Extract genuine popular artists from live trending songs instead of keyword-searching
    // "Top <Language> Artists" (which returns random uploaders with the language name).
    final trendingSongs = await SaavnClient.getTrending(language: language);
    final Map<String, String> candidateArtistIds = {};
    final List<String> orderedCandidates = [];

    for (final s in trendingSongs) {
      for (final genuineName in ArtistSanitizer.extractAllGenuineArtists(s.artist)) {
        final norm = SongRepository.normalizeArtist(genuineName);
        if (norm.isEmpty || candidateArtistIds.containsKey(norm)) continue;
        final dummySong = Song(id: '', title: genuineName, artist: genuineName, album: '', coverUrl: '');
        if (SongRepository.isLanguageMismatch(dummySong, language)) continue;
        candidateArtistIds[norm] = s.artistId ?? '';
        orderedCandidates.add(genuineName);
        if (orderedCandidates.length >= 16) break;
      }
      if (orderedCandidates.length >= 16) break;
    }

    final List<Map<String, dynamic>> enriched = [];
    final avatarFutures = orderedCandidates.map((rawName) async {
      final name = Song.sanitize(rawName);
      if (!ArtistSanitizer.isGenuineArtist(name)) return null;

      String img = SongRepository.getVerifiedAvatar(name);
      if (img.isEmpty) {
        try {
          img = (await SaavnClient.getArtistImage(name)
                  .timeout(const Duration(seconds: 3), onTimeout: () => null)) ??
              '';
        } catch (e) {
          AppLogger.debug('SongRepository', 'getArtistImage notice for "$name": $e');
        }
      }
      if (!ArtistSanitizer.isRealArtistPortrait(img) && !SongRepository.isArtistVerified(name)) {
        return null;
      }
      final norm = SongRepository.normalizeArtist(name);
      return {
        'id': candidateArtistIds[norm]?.isNotEmpty == true ? candidateArtistIds[norm]! : 'art_$norm',
        'name': name,
        'image': img,
      };
    });

    for (final entry in await Future.wait(avatarFutures)) {
      if (entry != null) enriched.add(entry);
    }

    // When Tamil is selected, ensure all 7 core Tamil artist seeds are present
    if (isTamil) {
      for (final seed in SongRepository.tamilArtistSeeds.reversed) {
        final existingIdx = enriched.indexWhere((a) =>
            ArtistSanitizer.areSameOrVariantArtists(a['name']?.toString() ?? '', seed));
        final seedAvatar = SongRepository.getVerifiedAvatar(seed);
        if (existingIdx >= 0) {
          final existing = enriched.removeAt(existingIdx);
          existing['name'] = seed;
          if (seedAvatar.isNotEmpty) existing['image'] = seedAvatar;
          enriched.insert(0, existing);
        } else {
          enriched.insert(0, {
            'id': 'seed_${SongRepository.normalizeArtist(seed)}',
            'name': seed,
            'image': seedAvatar,
          });
        }
      }
    }

    // Prioritize user's favorite artists from Supabase
    try {
      final supaUser = SupabaseService.currentUser;
      if (supaUser != null) {
        final favArtists = await SupabaseService.fetchFavoriteArtists(supaUser.id);
        for (final fa in favArtists.reversed) {
          final faName = fa['artist_name']?.toString() ?? '';
          final customImg = fa['artist_image']?.toString();
          final vAvatar = SongRepository.getVerifiedAvatar(faName);
          final avatar = (customImg != null && customImg.isNotEmpty)
              ? customImg
              : (vAvatar.isNotEmpty ? vAvatar : '');
          if (!enriched.any((a) => ArtistSanitizer.areSameOrVariantArtists(a['name']?.toString() ?? '', faName))) {
            enriched.insert(0, {
              'id': 'fav_${SongRepository.normalizeArtist(faName)}',
              'name': faName,
              'image': avatar.isNotEmpty ? avatar : (SongRepository._verifiedArtistAvatars.values.firstOrNull ?? ''),
            });
          }
        }
      }
    } catch (e) {
      AppLogger.log('SongRepository', 'Enriching favorite artists fallback: $e');
    }

    // Deduplicate canonical variants (e.g. "A.R. Rahman" vs "A. R. Rahman")
    final List<Map<String, dynamic>> deduped = [];
    for (final a in enriched) {
      final name = a['name']?.toString() ?? '';
      if (name.isEmpty) continue;
      if (!deduped.any((existing) => ArtistSanitizer.areSameOrVariantArtists(existing['name']?.toString() ?? '', name))) {
        deduped.add(a);
      }
    }

    if (deduped.isNotEmpty) {
      return deduped;
    }
  } catch (e) {
    AppLogger.log('SongRepository', 'getPopularArtists fallback: $e');
  }

  // Verified fallback curated list for South Indian / Tamil music
  if (isTamil) {
    return SongRepository.tamilArtistSeeds.map((seed) {
      final norm = SongRepository.normalizeArtist(seed);
      return {
        'id': 'seed_$norm',
        'name': seed,
        'image': SongRepository._verifiedArtistAvatars[norm] ?? '',
      };
    }).toList();
  }

  return SongRepository._verifiedArtistAvatars.entries.map((e) {
    final titleCaseName = e.key
        .split(' ')
        .map((w) => w.isNotEmpty ? '${w[0].toUpperCase()}${w.substring(1)}' : '')
        .join(' ');
    return {
      'id': e.key,
      'name': titleCaseName,
      'image': e.value,
    };
  }).toList();
}
