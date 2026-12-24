import '../../domain/models/song.dart';
import '../../services/platform/artist_sanitizer.dart';
import '../../services/youtube_client.dart';

/// Pure title/artist cleaning and audio-match verification helpers for [DefaultStreamResolver].
class StreamMatchUtils {
  static String extractCleanBaseTitle(String title, [String? artist]) {
    var cleaned = Song.sanitize(title);
    cleaned = cleaned.replaceAll(RegExp(r'["'']'), '');
    cleaned = cleaned.replaceAll(RegExp(r'[\(\[\{].*?[\)\]\}]'), ' ');
    final splitParts = cleaned.split(RegExp(r'[-–—|/]|(?:\b(feat|ft)\b)', caseSensitive: false));
    if (splitParts.length > 1) {
      final part0 = splitParts[0].trim();
      final part1 = splitParts[1].trim();
      if (artist != null && artist.isNotEmpty) {
        final normArtist = artist.toLowerCase().trim();
        final normPart0 = part0.toLowerCase();
        if (normPart0 == normArtist || normArtist.contains(normPart0) || normPart0.contains(normArtist)) {
          cleaned = part1;
        } else {
          cleaned = part0;
        }
      } else {
        cleaned = part0;
      }
    } else if (splitParts.isNotEmpty && splitParts.first.trim().isNotEmpty) {
      cleaned = splitParts.first.trim();
    }
    cleaned = cleaned.replaceAll(
      RegExp(r'\b(official|video|audio|lyric|lyrical|hd|4k|full video|song|teaser|trailer|remix|lofi)\b', caseSensitive: false),
      ' ',
    );
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    return cleaned.isNotEmpty ? cleaned : Song.sanitize(title);
  }

  static String extractFirstArtist(String artist) {
    var cleaned = Song.sanitize(artist);
    cleaned = cleaned.replaceAll(RegExp(r'["'']'), '');
    cleaned = cleaned.replaceAll(RegExp(r'[\(\[\{].*?[\)\]\}]'), ' ');
    cleaned = cleaned.replaceAll(RegExp(r'\b\d+(\.\d+)?[kmb]?\s*views\b', caseSensitive: false), ' ');
    cleaned = cleaned.replaceAll(
      RegExp(r'\b(sony\s*music|t-series|zeemusic|saregama|aditya\s*music|think\s*music|speed\s*records|yrf|tips\s*official)\b', caseSensitive: false),
      ' ',
    );
    final parts = cleaned.split(RegExp(r'[,&|/]|(?:\b(feat|ft|and)\b)', caseSensitive: false));
    if (parts.isNotEmpty && parts.first.trim().isNotEmpty) {
      cleaned = parts.first.trim();
    }
    final words = cleaned.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isNotEmpty) {
      if (words[0].length <= 3 && words.length > 1) {
        return '${words[0]} ${words[1]}'.trim();
      }
      return words[0].trim();
    }
    return cleaned.trim();
  }

  static String extractCleanTitleOnly(String title) {
    var cleaned = Song.sanitize(title);
    cleaned = cleaned.replaceAll(RegExp(r'["'']'), '');
    cleaned = cleaned.replaceAll(RegExp(r'[\(\[\{].*?[\)\]\}]'), ' ');
    cleaned = cleaned.replaceAll(
      RegExp(r'\b(official|video|audio|lyric|lyrical|hd|4k|full video|song|teaser|trailer|remix|lofi|music video|visualizer)\b', caseSensitive: false),
      ' ',
    );
    cleaned = cleaned.replaceAll(RegExp(r'[-–—|/_]'), ' ');
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    return cleaned.isNotEmpty ? cleaned : Song.sanitize(title);
  }

  static String cleanYouTubeTitle(String title, String artist) {
    var cleaned = YouTubeClient.cleanTitle(title);
    cleaned = cleaned.replaceAll(RegExp(r'[\(\[\{].*?[\)\]\}]'), ' ');
    cleaned = cleaned.replaceAll(
      RegExp(r'\b(official|video|audio|lyric|lyrical|hd|4k|full video|video song|song|teaser|trailer|remix|lofi|music video|visualizer)\b', caseSensitive: false),
      ' ',
    );
    cleaned = cleaned.replaceAll(RegExp(r'[\|\-–—:_]'), ' ');
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) cleaned = title.trim();

    final cleanArtist = (artist.isNotEmpty && !ArtistSanitizer.isRecordLabelOrChannel(artist))
        ? artist.trim()
        : '';
    if (cleanArtist.isNotEmpty && !cleaned.toLowerCase().contains(cleanArtist.toLowerCase())) {
      return '$cleaned $cleanArtist'.trim();
    }
    return cleaned;
  }

  static bool isLongFormOrCompilation(Song song) {
    if (song.duration > 600) return true;
    final titleLower = song.title.toLowerCase();
    const compilationKeywords = [
      'jukebox',
      'playlist',
      'all songs',
      'hit songs',
      'hits songs',
      'non stop',
      'non-stop',
      'full album',
      'audio songs',
      'top trending',
      'songs tamil',
      'best of',
      'mashup',
      'mega hit',
      'audio jukebox',
      'jukebox songs',
    ];
    for (final kw in compilationKeywords) {
      if (titleLower.contains(kw)) return true;
    }
    return false;
  }

  static final List<RegExp> _variantTagPatterns = [
    RegExp(r'\bremix\b'),
    RegExp(r'\bslowed\b'),
    RegExp(r'\breverb\b'),
    RegExp(r'\blo-?fi\b'),
    RegExp(r'\bacoustic\b'),
    RegExp(r'\bunplugged\b'),
    RegExp(r'\blive\b'),
    RegExp(r'\binstrumental\b'),
    RegExp(r'\bkaraoke\b'),
    RegExp(r'\bsped\s+up\b'),
    RegExp(r'\bnightcore\b'),
    RegExp(r'\b8d\b'),
    RegExp(r'\bcover\b'),
    RegExp(r'\bmashup\b'),
  ];

  static bool hasVariantMismatch(String titleA, String titleB) {
    final lowerA = titleA.toLowerCase();
    final lowerB = titleB.toLowerCase();
    for (final pattern in _variantTagPatterns) {
      if (pattern.hasMatch(lowerA) != pattern.hasMatch(lowerB)) {
        return true;
      }
    }
    return false;
  }

  static bool hasCrossScriptMismatch(String targetTitle, String candTitle) {
    final scriptPatterns = <RegExp>[
      RegExp(r'[\u0B80-\u0BFF]'), // Tamil
      RegExp(r'[\u0900-\u097F]'), // Devanagari
      RegExp(r'[\u0C00-\u0C7F]'), // Telugu
      RegExp(r'[\u0C80-\u0CFF]'), // Kannada
      RegExp(r'[\u0D00-\u0D7F]'), // Malayalam
      RegExp(r'[\u0980-\u09FF]'), // Bengali
      RegExp(r'[\u0A80-\u0AFF]'), // Gujarati
      RegExp(r'[\u0A00-\u0A7F]'), // Gurmukhi
    ];
    for (final targetScript in scriptPatterns) {
      if (targetScript.hasMatch(targetTitle) && !targetScript.hasMatch(candTitle)) {
        if (scriptPatterns.any((other) => other != targetScript && other.hasMatch(candTitle))) {
          return true;
        }
      }
    }
    return false;
  }

  static bool verifyMatch(Song candidate, Song target) {
    final normTargetTitle = normalizeForComparison(target.title);
    final normCandTitle = normalizeForComparison(candidate.title);
    if (normTargetTitle.isEmpty || normCandTitle.isEmpty) return false;

    if (hasVariantMismatch(target.title, candidate.title)) {
      return false;
    }

    if (hasCrossScriptMismatch(target.title, candidate.title)) {
      return false;
    }

    final targetTitleWords = normTargetTitle.split(' ').where((w) => w.isNotEmpty).toList();
    final candTitleWords = normCandTitle.split(' ').where((w) => w.isNotEmpty).toList();

    bool containsWholeTokens(String haystack, String needle) {
      if (needle.isEmpty) return false;
      return RegExp('(?:^|\\s)${RegExp.escape(needle)}(?:\\s|\$)').hasMatch(haystack);
    }

    final bool isExactTitleMatch = (normTargetTitle == normCandTitle);
    final int maxTitleLen = targetTitleWords.length > candTitleWords.length
        ? targetTitleWords.length
        : candTitleWords.length;
    final int minTitleLen = targetTitleWords.length < candTitleWords.length
        ? targetTitleWords.length
        : candTitleWords.length;
    final bool lengthProportionClose = maxTitleLen == 0 || (minTitleLen / maxTitleLen) >= 0.75;
    final bool isTokenContained = containsWholeTokens(normTargetTitle, normCandTitle) ||
        containsWholeTokens(normCandTitle, normTargetTitle);
    final bool isDirectTitleMatch = isExactTitleMatch ||
        (lengthProportionClose && isTokenContained);

    if (target.duration > 0 && candidate.duration > 0) {
      final diff = (candidate.duration - target.duration).abs();
      final allowedTolerance = ((isDirectTitleMatch || isTokenContained) && (target.source == 'youtube' || candidate.source == 'youtube')) ? 45 : 20;
      if (diff > allowedTolerance) {
        return false;
      }
    }

    final normTargetArtist = normalizeForComparison(target.artist);
    final normCandArtist = normalizeForComparison(candidate.artist);
    const genericArtists = {'various artists', 'various', 'unknown', 'unknown artist', 'topic', 'vevo', 'official', 'channel'};

    final bool hasTargetArtist = normTargetArtist.isNotEmpty && !genericArtists.contains(normTargetArtist);
    final bool hasCandArtist = normCandArtist.isNotEmpty && !genericArtists.contains(normCandArtist);

    bool isArtistMatch = true;
    if (hasTargetArtist && hasCandArtist) {
      final targetArtistWords = normTargetArtist.split(' ').where((w) => w.length > 2).toSet();
      final candArtistWords = normCandArtist.split(' ').where((w) => w.length > 2).toSet();

      final bool artistsDirectlyMatch = normTargetArtist == normCandArtist ||
          normTargetArtist.contains(normCandArtist) ||
          normCandArtist.contains(normTargetArtist);

      final int artistOverlapCount = targetArtistWords.intersection(candArtistWords).length;
      final int minArtistWords = targetArtistWords.length < candArtistWords.length
          ? targetArtistWords.length
          : candArtistWords.length;
      final bool artistTokenOverlap = minArtistWords > 0 &&
          (artistOverlapCount / minArtistWords) >= 0.5 &&
          (artistOverlapCount >= 2 || (targetArtistWords.length == 1 && candArtistWords.length == 1));

      final bool artistInCrossTitle = normTargetTitle.contains(normCandArtist) || normCandTitle.contains(normTargetArtist);
      final rawTargetLower = target.title.toLowerCase();
      final rawCandLower = candidate.title.toLowerCase();
      final bool artistInRawTarget = rawTargetLower.contains(normCandArtist) || rawCandLower.contains(normTargetArtist);

      isArtistMatch = artistsDirectlyMatch || artistTokenOverlap || artistInCrossTitle || artistInRawTarget;

      if (!isArtistMatch) {
        final bool hasBothDurations = target.duration > 0 && candidate.duration > 0;
        final int durDiff = hasBothDurations
            ? (target.duration - candidate.duration).abs()
            : -1;
        final bool isTargetFromYouTube = target.source == 'youtube' || ArtistSanitizer.isRecordLabelOrChannel(target.artist);
        final bool isCatalogWithCloseDur = target.source == 'catalog' && durDiff <= 15;
        final bool canBypassArtist = isExactTitleMatch &&
            hasBothDurations &&
            ((isTargetFromYouTube && durDiff <= 45) || isCatalogWithCloseDur);
        if (!canBypassArtist) {
          return false;
        }
      }
    }

    if (isDirectTitleMatch || (isArtistMatch && isTokenContained)) {
      return true;
    }

    final candWords = normCandTitle.split(' ').where((w) => w.length > 2).toSet();
    final targetWords = normTargetTitle.split(' ').where((w) => w.length > 2).toSet();
    if (candWords.isNotEmpty && targetWords.isNotEmpty) {
      final intersection = candWords.intersection(targetWords);
      final overlapCand = intersection.length / candWords.length;
      final overlapTarget = intersection.length / targetWords.length;
      if (overlapCand >= 0.75 && overlapTarget >= 0.75) {
        return true;
      }
    }

    return false;
  }

  static String normalizeForComparison(String text) {
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'^@[a-z0-9_.]+\s*[-:|~–—]?\s*'), ' ')
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
