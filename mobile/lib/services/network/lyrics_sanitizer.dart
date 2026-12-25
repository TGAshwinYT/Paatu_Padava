import 'package:html_unescape/html_unescape.dart';

import '../../domain/models/song.dart';
import '../../logic/lyrics/indic_romanizer.dart';

/// Title/artist sanitization, candidate generation, and similarity scoring
/// extracted from [LyricsClient] for modular size compliance.
class LyricsSanitizer {
  LyricsSanitizer._();

  static final HtmlUnescape _unescape = HtmlUnescape();

  static String sanitizeTitle(String rawTitle) {
    if (rawTitle.isEmpty) return '';
    var t = _unescape.convert(Song.sanitize(rawTitle));

    t = t.replaceAll(RegExp(r'^@[a-zA-Z0-9_.]+\s*[-:|~–—]?\s*'), '');
    t = t.replaceAll(RegExp(r'^\d{1,3}[\s.\-_:]+\s*'), '');
    t = t.replaceAll(
      RegExp(
        r'\[\s*(?:masstamilan|starmusiq|isaimini|senlyrics|123musiq|songslover|tamildada|mp3paw)[^\]]*\]',
        caseSensitive: false,
      ),
      '',
    );
    t = t.replaceAll(RegExp(r'\|.*$'), '');
    t = t.replaceAll(RegExp(r'\s*-\s*from\b.*$', caseSensitive: false), '');
    t = t.replaceAll(
      RegExp(
        r'\s*[\(\[][Ff]rom\s+["\u201c\u201d\u2018\u2019]?[^)\u201d\]]+["\u201c\u201d\u2018\u2019]?[\)\]]',
      ),
      '',
    );
    t = t.replaceAll(
      RegExp(
        r'\s*[\(\[](?:tamil|telugu|hindi|malayalam|kannada|bengali|marathi|punjabi|english|bhojpuri|gujarati)[\)\]]',
        caseSensitive: false,
      ),
      '',
    );
    t = t.replaceAll(
      RegExp(
        r'\s*[\(\[](?:slowed(?:\s*[\+&]\s*reverb)?|reverb|bass\s*boosted|8d\s*audio|lo-?fi|sped\s*up|speed\s*up)[\)\]]',
        caseSensitive: false,
      ),
      '',
    );
    t = t.replaceAll(
      RegExp(
        r'\s*[\(\[][^\)\]]*(?:official|audio|video|lyric|lyrical|soundtrack|ost|theme|score|remaster|full\s*song|visuali[sz]er|motion\s*poster|teaser|trailer|color\s*coded)[^\)\]]*[\)\]]',
        caseSensitive: false,
      ),
      '',
    );
    t = t.replaceAll(
      RegExp(
        r'\s*[\(\[](?:feat\.?|ft\.?|featuring)\s+[^)\]]+[\)\]]',
        caseSensitive: false,
      ),
      '',
    );
    t = t.replaceAll(
      RegExp(
        r'\b(lyrical|video song|audio song|full song|full video|4k|8k|hd|uhd|1080p|720p|remastered|lyrics? video|promo|visuali[sz]er)\b',
        caseSensitive: false,
      ),
      '',
    );
    t = t.replaceAll(RegExp(r'\[[^\]]*\]'), '');
    t = t.replaceAll(
      RegExp(r'\s+\b(?:feat\.?|ft\.?|featuring)\b\s+.*$', caseSensitive: false),
      '',
    );
    t = t.replaceAll(
      RegExp(
        r'\s*-\s*(?:remaster(?:ed)?(?:\s*\d{4})?|radio edit|deluxe(?:\s*edition)?|live(?:\s*at\b.*)?|mono|stereo)\b.*$',
        caseSensitive: false,
      ),
      '',
    );
    t = t.replaceAll(RegExp(r'[\(\)]'), ' ');
    t = t.replaceAll(RegExp(r'^[\s\-–—:~|/,.\+]+|[\s\-–—:~|/,.\+]+$'), '');
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t;
  }

  static List<String> generateTitleCandidates(
    String rawTitle, {
    String? artist,
    String? album,
  }) {
    final cleanBase = sanitizeTitle(rawTitle);
    if (cleanBase.isEmpty && !rawTitle.contains('|')) return const [];

    final candidates = <String>[];
    final seen = <String>{};

    void addCandidate(String s) {
      final trimmed =
          s.replaceAll(RegExp(r'^[\s\-–—:~|/,.\+]+|[\s\-–—:~|/,.\+]+$'), '').trim();
      if (trimmed.length >= 2 && seen.add(trimmed.toLowerCase())) {
        candidates.add(trimmed);
      }
    }

    final cleanArtist =
        (artist != null && artist.isNotEmpty) ? sanitizeArtist(artist).toLowerCase() : '';
    final cleanAlbum = (album != null &&
            album.isNotEmpty &&
            album.toLowerCase() != 'unknown album')
        ? sanitizeTitle(album).toLowerCase()
        : '';

    final preBracket = rawTitle.split(RegExp(r'[\(\[\{]')).first.trim();
    final cleanPre = sanitizeTitle(preBracket);
    final preSeparatorMatch = RegExp(r'\s*([-–—:~])\s*').firstMatch(cleanPre);
    if (preSeparatorMatch != null) {
      final pA = cleanPre.substring(0, preSeparatorMatch.start).trim();
      final pB = cleanPre.substring(preSeparatorMatch.end).trim();
      if (cleanArtist.isNotEmpty &&
          (cleanArtist.contains(pA.toLowerCase()) ||
              pA.toLowerCase().contains(cleanArtist))) {
        addCandidate(pB);
      } else if (cleanArtist.isNotEmpty &&
          (cleanArtist.contains(pB.toLowerCase()) ||
              pB.toLowerCase().contains(cleanArtist))) {
        addCandidate(pA);
      } else if (cleanAlbum.isNotEmpty &&
          (cleanAlbum == pA.toLowerCase() || cleanAlbum.contains(pA.toLowerCase()))) {
        addCandidate(pB);
      } else {
        addCandidate(pB);
        addCandidate(pA);
      }
    } else if (cleanPre.isNotEmpty && cleanPre != cleanBase) {
      addCandidate(cleanPre);
    }

    // Split pipe-delimited YouTube titles (e.g., "Full Video | Hukum | Jailer")
    if (rawTitle.contains('|')) {
      for (final seg in rawTitle.split('|')) {
        final cleanedSeg = sanitizeTitle(seg);
        if (cleanedSeg.isEmpty) continue;
        final lowerSeg = cleanedSeg.toLowerCase();
        if (cleanAlbum.isNotEmpty && lowerSeg == cleanAlbum) continue;
        if (cleanArtist.isNotEmpty && lowerSeg == cleanArtist) continue;
        addCandidate(cleanedSeg);
      }
    }

    final separatorMatch = RegExp(r'\s*([-–—:~])\s*').firstMatch(cleanBase);
    if (separatorMatch != null) {
      final partA = cleanBase.substring(0, separatorMatch.start).trim();
      final partB = cleanBase.substring(separatorMatch.end).trim();
      if (partA.isNotEmpty && partB.isNotEmpty) {
        final lowerA = partA.toLowerCase();
        final lowerB = partB.toLowerCase();
        if (cleanArtist.isNotEmpty &&
            (cleanArtist.contains(lowerA) || lowerA.contains(cleanArtist))) {
          addCandidate(partB);
          addCandidate(cleanBase);
        } else if (cleanArtist.isNotEmpty &&
            (cleanArtist.contains(lowerB) || lowerB.contains(cleanArtist))) {
          addCandidate(partA);
          addCandidate(cleanBase);
        } else if (cleanAlbum.isNotEmpty &&
            (cleanAlbum == lowerA || cleanAlbum.contains(lowerA))) {
          addCandidate(partB);
          addCandidate(cleanBase);
        } else {
          addCandidate(partB);
          addCandidate(cleanBase);
          addCandidate(partA);
        }
      }
    }

    addCandidate(cleanBase);

    if (cleanArtist.isNotEmpty && cleanBase.toLowerCase().startsWith(cleanArtist)) {
      addCandidate(cleanBase.substring(cleanArtist.length).trim());
    }
    if (cleanAlbum.isNotEmpty && cleanBase.toLowerCase().startsWith(cleanAlbum)) {
      addCandidate(cleanBase.substring(cleanAlbum.length).trim());
    }

    // Add romanized fallback for Tamil/Indic-script titles (LRCLIB often stores Latin script).
    if (cleanBase.isNotEmpty && IndicRomanizer.hasIndicScript(cleanBase)) {
      addCandidate(IndicRomanizer.romanize(cleanBase));
    }

    return candidates;
  }

  static String sanitizeArtist(String rawArtist) {
    if (rawArtist.isEmpty) return '';
    var a = _unescape.convert(Song.sanitize(rawArtist));

    a = a.replaceAll(
      RegExp(
        r'\b(sony\s*music.*|think\s*music.*|zee\s*music.*|t-series.*|aditya\s*music.*|lahari\s*music.*|speed\s*records.*|saregama.*|tips\s*official.*|yrf.*|vevo.*)\b',
        caseSensitive: false,
      ),
      '',
    );
    a = a.replaceAll(
      RegExp(
        r'\b(\d+[\d,.]*\s*(?:views|subscribers|plays)|topic|official)\b',
        caseSensitive: false,
      ),
      '',
    );
    a = a.replaceAll(RegExp(r',(\s*,)+'), ',');

    final parts = a.split(RegExp(r'[,&/|]|(?:\s+feat\.?|\s+ft\.)', caseSensitive: false));
    var primary = parts.isNotEmpty ? parts.first.trim() : a.trim();
    primary = primary
        .replaceAll(
          RegExp(
            r'^[^\w\s\u0B80-\u0BFF\u0C00-\u0C7F\u0C80-\u0CFF\u0D00-\u0D7F\u0900-\u097F]+|[^\w\s\u0B80-\u0BFF\u0C00-\u0C7F\u0C80-\u0CFF\u0D00-\u0D7F\u0900-\u097F]+$',
          ),
          '',
        )
        .trim();
    return primary;
  }

  /// Returns true if a LRCLIB candidate's trackName/artistName has strong
  /// overlap with any of [titleCandidates] (and [primaryArtist] when known).
  static bool isCandidateTitleCompatible(
    Map<String, dynamic> candidate,
    List<String> titleCandidates, {
    String primaryArtist = '',
  }) {
    final candTitle = (candidate['trackName'] as String? ??
            candidate['name'] as String? ??
            '')
        .toLowerCase();
    if (candTitle.isEmpty) return true;
    final tokenRegex = RegExp(r'[^a-z0-9\u0B80-\u0BFF\u0C00-\u0C7F\u0C80-\u0CFF\u0D00-\u0D7F\u0900-\u097F]+');
    final candTokens = candTitle.split(tokenRegex).where((t) => t.length >= 2).toSet();
    if (candTokens.isEmpty) return true;

    bool titleMatches = false;
    for (final q in titleCandidates) {
      final qTokens = q.toLowerCase().split(tokenRegex).where((t) => t.length >= 2).toSet();
      if (qTokens.isEmpty) continue;
      final overlap = candTokens.intersection(qTokens).length;
      final required = qTokens.length <= 2 ? qTokens.length : (qTokens.length * 0.6).ceil();
      if (overlap >= required) {
        titleMatches = true;
        break;
      }
    }
    if (!titleMatches) return false;

    final candArtist = (candidate['artistName'] as String? ?? '').toLowerCase();
    final normTargetArtist = primaryArtist.trim().toLowerCase();
    if (normTargetArtist.isNotEmpty && candArtist.isNotEmpty) {
      if (candArtist.contains(normTargetArtist) || normTargetArtist.contains(candArtist)) {
        return true;
      }
      final targetTokens = normTargetArtist.split(tokenRegex).where((t) => t.length >= 2).toSet();
      final candArtistTokens = candArtist.split(tokenRegex).where((t) => t.length >= 2).toSet();
      if (targetTokens.isNotEmpty && candArtistTokens.isNotEmpty) {
        if (targetTokens.intersection(candArtistTokens).isEmpty) return false;
      }
    }
    return true;
  }
}
