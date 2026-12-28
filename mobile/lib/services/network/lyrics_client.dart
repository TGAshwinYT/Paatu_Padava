import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import '../../domain/models/lyrics_state.dart';
import '../../logic/lyrics/indic_romanizer.dart';
import '../../domain/models/song.dart';
import '../platform/app_logger.dart';
import 'lyrics_fallback_providers.dart';
import '../search/lyrics_search_service.dart';
import '../../domain/models/track_entity.dart';
import 'lyrics_sanitizer.dart';
import 'lyrics_word_tag_parser.dart';

/// Represents a single word in a synchronized lyric line with start and end timestamps.
class LyricWord {
  final String text;
  final String? romanizedText;
  final Duration start;
  final Duration end;

  const LyricWord({
    required this.text,
    this.romanizedText,
    required this.start,
    required this.end,
  });

  /// Calculates the 0.0 - 1.0 progress of this word for a given audio position.
  double progressAt(Duration position) {
    if (position <= start) return 0.0;
    if (position >= end) return 1.0;
    final total = end.inMilliseconds - start.inMilliseconds;
    if (total <= 0) return 1.0;
    final elapsed = position.inMilliseconds - start.inMilliseconds;
    return (elapsed / total).clamp(0.0, 1.0);
  }
}

/// Single parsed lyric line with timestamps, words, and optional romanized text.
class LyricLine {
  final Duration timestamp;
  final Duration? endTimestamp;
  final String text;
  final String? romanizedText;
  final bool isBgm;
  final List<LyricWord> words;

  const LyricLine({
    required this.timestamp,
    this.endTimestamp,
    required this.text,
    this.romanizedText,
    this.isBgm = false,
    this.words = const [],
  });
}

/// Direct on-device Lyrics client communicating directly with LRCLIB & JioSaavn.
/// Bypasses backend server completely, provides 0ms memory & Hive caching,
/// duration-scored LRC selection, and auto-timed progressive plain lyrics.
class LyricsClient {
  static final LyricsClient instance = LyricsClient._internal();
  LyricsClient._internal();

  static final http.Client _http = http.Client();
  static const String _userAgent = 'PaatuPadava/1.0 (Flutter)';
  static const String _boxName = 'lyrics_cache';
  static const int _maxMemoryCacheSize = 100;

  final Map<String, LyricsState> _memoryCache = {};
  final Map<String, ({String title, String artist, String? album, int duration, String coverUrl, String source, String language})> _trackMeta = {};
  final Map<String, List<Map<String, dynamic>>> _candidatesCache = {};

  void _putCandidatesCache(String trackId, List<Map<String, dynamic>> candidates) {
    _candidatesCache.remove(trackId);
    if (_candidatesCache.length >= _maxMemoryCacheSize) {
      _candidatesCache.remove(_candidatesCache.keys.first);
    }
    _candidatesCache[trackId] = candidates;
  }

  /// Exposes memory cache for test verification
  @visibleForTesting
  Map<String, LyricsState> get memoryCache => _memoryCache;

  /// Exposes candidates cache for test verification
  @visibleForTesting
  Map<String, List<Map<String, dynamic>>> get candidatesCache => _candidatesCache;

  Future<Box?> _getBox() async {
    try {
      if (Hive.isBoxOpen(_boxName)) {
        return Hive.box(_boxName);
      }
      return await Hive.openBox(_boxName);
    } catch (_) {
      return null;
    }
  }

  // ================= 1. Title & Artist Sanitization ================= //

  static String sanitizeTitle(String rawTitle) =>
      LyricsSanitizer.sanitizeTitle(rawTitle);

  static List<String> generateTitleCandidates(
    String rawTitle, {
    String? artist,
    String? album,
  }) =>
      LyricsSanitizer.generateTitleCandidates(
        rawTitle,
        artist: artist,
        album: album,
      );

  static String sanitizeArtist(String rawArtist) =>
      LyricsSanitizer.sanitizeArtist(rawArtist);

  // ================= 2. LRC Parser & Plain-Text Auto-Timer ================= //

  /// Checks if a string has LRC timestamp formatting: [mm:ss.xx]
  static bool isLrc(String text) {
    return RegExp(r'\[(\d+):(\d+(?:\.\d+)?)\]').hasMatch(text);
  }

  /// Converts plain text lyrics into auto-timed synchronized LRC format by evenly
  /// assigning progressive timestamps across the track body (5% intro, 10% outro margin).
  static String plainLyricsToAutoTimedLrc(String plainLyrics, int durationSeconds) {
    final rawLines = plainLyrics
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (rawLines.isEmpty) return '';

    final totalDurationMs = (durationSeconds > 0 ? durationSeconds : 180) * 1000;
    final introMs = (totalDurationMs * 0.05).toInt(); // 5% intro
    final outroMs = (totalDurationMs * 0.10).toInt(); // 10% outro
    final bodyDurationMs = math.max(1000, totalDurationMs - introMs - outroMs);

    final buffer = StringBuffer();
    for (int i = 0; i < rawLines.length; i++) {
      final lineMs = introMs + ((i * bodyDurationMs) ~/ rawLines.length);
      final min = lineMs ~/ 60000;
      final sec = (lineMs % 60000) ~/ 1000;
      final hundredths = (lineMs % 1000) ~/ 10;
      final minStr = min.toString().padLeft(2, '0');
      final secStr = sec.toString().padLeft(2, '0');
      final msStr = hundredths.toString().padLeft(2, '0');
      buffer.writeln('[$minStr:$secStr.$msStr] ${rawLines[i]}');
    }
    return buffer.toString().trim();
  }

  /// Allocates words across the line duration using Phonetic Length & Vowel weighting.
  static List<LyricWord> allocateWordsForLine(
    String text,
    String? romanizedText,
    Duration start,
    Duration end,
  ) {
    if (text.trim().isEmpty) return const [];

    final rawWords = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (rawWords.isEmpty) return const [];

    final rawRomWords = (romanizedText != null && romanizedText.trim().isNotEmpty)
        ? romanizedText.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList()
        : null;

    final totalDurationMs = (end - start).inMilliseconds;
    // Cap singing duration so long gaps don't cause unrealistically slow word sweeps
    final maxReasonableDuration = math.max(1500, rawWords.length * 750);
    final effectiveDurationMs = totalDurationMs > 0
        ? math.min(totalDurationMs, maxReasonableDuration)
        : rawWords.length * 400;

    // Calculate phonetic weights (character count + vowel multiplier)
    final weights = <double>[];
    for (int i = 0; i < rawWords.length; i++) {
      final w = rawWords[i];
      // Count vowels (Latin aeiou + Indic vowel diacritics)
      final vowelMatches = RegExp(r'[aeiouAEIOU\u0BBE-\u0BCD\u0C3E-\u0C4D\u093E-\u094D\u0D3E-\u0D4D]').allMatches(w).length;
      double weight = math.max(1.0, w.length.toDouble() + (vowelMatches * 1.5));
      // Phrase-final elongated note bonus for lines with 2+ words
      if (i == rawWords.length - 1 && rawWords.length >= 2) {
        weight *= 1.25;
      }
      weights.add(weight);
    }

    final totalWeight = weights.fold<double>(0.0, (sum, w) => sum + w);
    final result = <LyricWord>[];

    int currentMs = start.inMilliseconds;
    for (int i = 0; i < rawWords.length; i++) {
      final fraction = totalWeight > 0 ? (weights[i] / totalWeight) : (1.0 / rawWords.length);
      final wordDurationMs = math.max(120, (effectiveDurationMs * fraction).round());
      final wordStart = Duration(milliseconds: currentMs);
      final wordEnd = Duration(milliseconds: currentMs + wordDurationMs);

      final romWord = (rawRomWords != null && i < rawRomWords.length) ? rawRomWords[i] : null;

      result.add(LyricWord(
        text: rawWords[i],
        romanizedText: romWord,
        start: wordStart,
        end: wordEnd,
      ));

      currentMs += wordDurationMs;
    }

    return result;
  }

  /// Saves user-selected or manually pasted lyrics for [trackId] with highest priority.
  void saveCustomLyrics(String trackId, String rawLyrics, DualLyrics dual, {int durationSeconds = 0}) {
    final state = LyricsState.loaded(rawLyrics, dualLyrics: dual);
    _putMemoryCache(trackId, state);
    _savePersistentCache(trackId, rawLyrics, dual, durationSeconds: durationSeconds);
  }

  /// Parses raw LRC string into sorted [LyricLine]s with [IndicRomanizer] support
  /// and dynamic BGM instrumental gap detection for Intro, Interludes, and Outro (>6s pauses).
  /// CRITICAL: Zero timestamp stretching/skew multipliers are applied!
  static List<LyricLine> parseLrc(String rawLyrics, {int? durationSeconds}) {
    if (rawLyrics.trim().isEmpty) return [];

    final timestampRegex = RegExp(r'\[(\d+):(\d+(?:\.\d+)?)\]');
    final wordTagRegex = LyricsWordTagParser.wordTagRegex;
    final rawLines = rawLyrics.split('\n');

    // Parse [offset:+500] / [offset:-200] header tag if present
    final offsetRegex = RegExp(r'^\[offset:\s*([+-]?\d+)\s*\]', caseSensitive: false);
    int headerOffsetMs = 0;
    for (final line in rawLines) {
      final m = offsetRegex.firstMatch(line.trim());
      if (m != null) {
        headerOffsetMs = int.tryParse(m.group(1)!) ?? 0;
        break;
      }
    }

    final List<LyricLine> parsed = [];

    for (final line in rawLines) {
      final matches = timestampRegex.allMatches(line);
      if (matches.isNotEmpty) {
        final strippedLineTags = line.replaceAll(timestampRegex, '');
        final taggedWords = LyricsWordTagParser.parseInlineWordTags(
          strippedLineTags,
          headerOffsetMs: headerOffsetMs,
        );
        final text = Song.sanitize(
          strippedLineTags.replaceAll(wordTagRegex, '').trim(),
        );
        if (text.isEmpty) continue;
        final romanized = IndicRomanizer.hasIndicScript(text) ? IndicRomanizer.romanize(text) : null;

        for (final m in matches) {
          final min = int.tryParse(m.group(1)!) ?? 0;
          final sec = double.tryParse(m.group(2)!) ?? 0.0;
          final rawMs = ((min * 60 + sec) * 1000).toInt();
          final effectiveMs = math.max(0, rawMs - headerOffsetMs);
          parsed.add(LyricLine(
            timestamp: Duration(milliseconds: effectiveMs),
            text: text,
            romanizedText: romanized,
            isBgm: false,
            words: taggedWords,
          ));
        }
      }
    }

    parsed.sort((a, b) => a.timestamp.compareTo(b.timestamp));

    if (parsed.isEmpty) return [];

    final List<LyricLine> result = [];

    // 1. Intro instrumental pause > 6s
    if (parsed.first.timestamp > const Duration(seconds: 6)) {
      result.add(LyricLine(
        timestamp: Duration.zero,
        endTimestamp: parsed.first.timestamp,
        text: '• • • ♪',
        isBgm: true,
      ));
    }

    // Estimate this song's typical vocal line pace (median gap <= 12s) for dynamic BGM detection.
    final lineGapsMs = <int>[];
    for (int i = 0; i < parsed.length - 1; i++) {
      final d = (parsed[i + 1].timestamp - parsed[i].timestamp).inMilliseconds;
      if (d > 500 && d <= 12000) lineGapsMs.add(d);
    }
    lineGapsMs.sort();
    final medianLineMs = lineGapsMs.isNotEmpty ? lineGapsMs[lineGapsMs.length ~/ 2] : 3800;
    final dynamicGapThresholdMs = math.max(7000, (medianLineMs * 1.65).round());

    // 2. Verse lines and middle instrumental interludes
    for (int i = 0; i < parsed.length; i++) {
      final current = parsed[i];
      Duration effectiveEnd;
      if (i < parsed.length - 1) {
        effectiveEnd = parsed[i + 1].timestamp;
      } else if (durationSeconds != null && durationSeconds > 0) {
        effectiveEnd = Duration(seconds: durationSeconds);
      } else {
        effectiveEnd = current.timestamp + const Duration(seconds: 4);
      }

      final words = current.words.isNotEmpty
          ? LyricsWordTagParser.finalizeWithLineEnd(current.words, effectiveEnd)
          : allocateWordsForLine(
              current.text,
              current.romanizedText,
              current.timestamp,
              effectiveEnd,
            );

      final lineWithWords = LyricLine(
        timestamp: current.timestamp,
        endTimestamp: effectiveEnd,
        text: current.text,
        romanizedText: current.romanizedText,
        isBgm: false,
        words: words,
      );

      result.add(lineWithWords);

      if (i < parsed.length - 1) {
        final next = parsed[i + 1];
        final gap = next.timestamp - current.timestamp;

        if (gap.inMilliseconds > dynamicGapThresholdMs) {
          final vocalMs = current.words.isNotEmpty
              ? (current.words.last.end - current.timestamp).inMilliseconds + 500
              : math.min((gap.inMilliseconds * 0.5).round(), (medianLineMs * 1.15).round()).clamp(2500, 5500);
          final bgmStart = current.timestamp + Duration(milliseconds: vocalMs);
          if (bgmStart + const Duration(seconds: 2) < next.timestamp) {
            result.add(LyricLine(
              timestamp: bgmStart,
              endTimestamp: next.timestamp,
              text: '• • • ♪',
              isBgm: true,
            ));
          }
        }
      }
    }

    // 3. Outro instrumental pause at the end of the song (>6s remaining after last vocal)
    if (durationSeconds != null && durationSeconds > 0 && parsed.isNotEmpty) {
      final totalDuration = Duration(seconds: durationSeconds);
      final lastLyric = parsed.last;
      final remaining = totalDuration - lastLyric.timestamp;

      if (remaining.inMilliseconds > dynamicGapThresholdMs + 1000) {
        final vocalMs = math.min((remaining.inMilliseconds * 0.5).round(), (medianLineMs * 1.25).round()).clamp(3000, 6000);
        final bgmStart = lastLyric.timestamp + Duration(milliseconds: vocalMs);
        if (bgmStart + const Duration(seconds: 2) < totalDuration) {
          result.add(LyricLine(
            timestamp: bgmStart,
            endTimestamp: totalDuration,
            text: '• • • ♪',
            isBgm: true,
          ));
        }
      }
    }

    return result;
  }

  /// Builds a [DualLyrics] model pre-computing romanized English lyrics via [IndicRomanizer].
  static DualLyrics buildDualLyrics(String lrc) {
    final isSynced = isLrc(lrc);
    final script = IndicRomanizer.detectScript(lrc);
    if (IndicRomanizer.hasIndicScript(lrc)) {
      final romanized = IndicRomanizer.romanizeLyrics(lrc);
      return DualLyrics(
        defaultLyrics: lrc,
        englishLyrics: romanized,
        detectedScript: script,
        isSynced: isSynced,
      );
    } else {
      return DualLyrics(
        defaultLyrics: lrc,
        englishLyrics: lrc,
        detectedScript: 'latin',
        isSynced: isSynced,
      );
    }
  }

  // ================= 3. Direct Fetch & Duration-Scoring ================= //

  /// Fetches lyrics with 0ms memory & Hive cache checking, querying LRCLIB directly with
  /// duration-scored candidate selection and JioSaavn fallback.
  static int _getLastLyricTimestamp(String lrc) {
    final matches = RegExp(r'\[(\d+):(\d+)(?:\.(\d+))?\]').allMatches(lrc);
    if (matches.isEmpty) return 0;
    final last = matches.last;
    final min = int.tryParse(last.group(1) ?? '0') ?? 0;
    final sec = int.tryParse(last.group(2) ?? '0') ?? 0;
    return min * 60 + sec;
  }

  Future<LyricsState> fetchLyrics({
    required String trackId,
    required String title,
    required String artist,
    String? album,
    int durationSeconds = 0,
    String coverUrl = '',
    String source = '',
    String language = '',
  }) async {
    if (trackId.isNotEmpty && title.isNotEmpty) {
      if (_trackMeta.length >= 200) _trackMeta.remove(_trackMeta.keys.first);
      _trackMeta[trackId] = (
        title: title,
        artist: artist,
        album: album,
        duration: durationSeconds,
        coverUrl: coverUrl,
        source: source,
        language: language,
      );
    }
    // 1. In-memory LRU cache check (0ms)
    final cachedMem = _memoryCache[trackId];
    if (cachedMem != null && cachedMem.status == LyricsStatus.loaded) {
      return cachedMem;
    }

    // 2. Persistent Hive storage check (0ms)
    final box = await _getBox();
    if (box != null) {
      final rawData = box.get('lyrics_$trackId');
      if (rawData is Map) {
        final lrc = rawData['lyrics']?.toString();
        if (lrc != null && lrc.trim().isNotEmpty) {
          final cachedDur = (rawData['duration'] as num?)?.toInt() ?? 0;
          final lastTs = _getLastLyricTimestamp(lrc);

          // Invalidate mismatched cache if duration was known and differs significantly (> 12s)
          bool isMismatched = false;
          if (durationSeconds >= 60) {
            if (cachedDur > 0 && (cachedDur - durationSeconds).abs() > 12) {
              isMismatched = true;
            } else if (cachedDur == 0 && lastTs > 0 && (lastTs - durationSeconds).abs() > 25 && lastTs < durationSeconds * 0.45) {
              isMismatched = true;
            }
          }

          if (isMismatched) {
            AppLogger.log('LyricsClient', 'Invalidating mismatched cached lyrics for $trackId (cached: ${cachedDur}s, actual: ${durationSeconds}s)');
            await box.delete('lyrics_$trackId');
            _memoryCache.remove(trackId);
          } else {
            final dual = DualLyrics(
              defaultLyrics: rawData['defaultLyrics']?.toString() ?? lrc,
              englishLyrics: rawData['englishLyrics']?.toString() ?? lrc,
              detectedScript: rawData['detectedScript']?.toString() ?? 'latin',
              isSynced: rawData['isSynced'] as bool? ?? isLrc(lrc),
            );
            final state = LyricsState.loaded(lrc, dualLyrics: dual);
            _putMemoryCache(trackId, state);
            _indexForLyricSearch(
              trackId: trackId,
              title: title,
              artist: artist,
              album: album,
              durationSeconds: durationSeconds,
              coverUrl: coverUrl,
              source: source,
              language: language,
              state: state,
            );
            return state;
          }
        }
      }
    }

    final titleCandidates = generateTitleCandidates(title, artist: artist, album: album);
    final primaryArtist = sanitizeArtist(artist);

    AppLogger.log(
      'LyricsClient',
      'Fetching lyrics on-device for "$title" (dur: ${durationSeconds}s). Candidates: $titleCandidates, Artist: "$primaryArtist"',
    );

    List<Map<String, dynamic>> allCandidates = [];
    final cleanAlbum = (album != null &&
            album.trim().isNotEmpty &&
            album.trim().toLowerCase() != 'unknown album')
        ? LyricsSanitizer.sanitizeTitle(album)
        : '';

    // Step 0: Direct LRCLIB /api/get exact match with known duration
    if (durationSeconds >= 45) {
      for (final cand in titleCandidates.take(2)) {
        try {
          final uriGet = Uri.parse('https://lrclib.net/api/get').replace(queryParameters: {
            'track_name': cand,
            if (primaryArtist.isNotEmpty) 'artist_name': primaryArtist,
            if (cleanAlbum.isNotEmpty) 'album_name': cleanAlbum,
            'duration': durationSeconds.toString(),
          });
          final resGet = await _http.get(uriGet, headers: {'User-Agent': _userAgent}).timeout(const Duration(seconds: 5));
          if (resGet.statusCode == 200) {
            final getJson = json.decode(resGet.body);
            if (getJson is Map<String, dynamic>) {
              allCandidates.add(getJson);
              final rawLrc = (getJson['syncedLyrics'] as String?)?.trim();
              if (rawLrc != null && rawLrc.isNotEmpty) {
                final candDur = ((getJson['duration'] as num?)?.toInt() ?? durationSeconds);
                final dual = buildDualLyrics(rawLrc);
                final state = LyricsState.loaded(rawLrc, dualLyrics: dual);
                _putCandidatesCache(trackId, allCandidates);
                _putMemoryCache(trackId, state);
                _savePersistentCache(trackId, rawLrc, dual, durationSeconds: candDur);
                AppLogger.log('LyricsClient', 'Direct LRCLIB /api/get exact hit for "$title" (dur: ${durationSeconds}s)');
                return state;
              }
            }
          }
        } catch (e) {
          AppLogger.log('LyricsClient', 'LRCLIB /api/get notice for "$cand": $e');
        }
      }
    }

    // Step 1: Specific track_name and artist_name search across generated title candidates
    for (final cand in titleCandidates.take(3)) {
      try {
        final uri1 = Uri.parse('https://lrclib.net/api/search').replace(queryParameters: {
          'track_name': cand,
          if (primaryArtist.isNotEmpty) 'artist_name': primaryArtist,
        });
        final res1 = await _http.get(uri1, headers: {'User-Agent': _userAgent}).timeout(const Duration(seconds: 5));
        if (res1.statusCode == 200) {
          final List data = json.decode(res1.body);
          final valid = data.whereType<Map<String, dynamic>>().toList();
          allCandidates.addAll(valid);

          final syncedMatches = valid.where((c) {
            final lrc = (c['syncedLyrics'] as String?)?.trim() ?? '';
            if (lrc.isEmpty) return false;
            if (!LyricsSanitizer.isCandidateTitleCompatible(c, titleCandidates, primaryArtist: primaryArtist)) {
              return false;
            }
            if (durationSeconds >= 60) {
              final lastTs = _getLastLyricTimestamp(lrc);
              if (lastTs > 0 && lastTs < durationSeconds * 0.40) return false;
            }
            return true;
          }).toList();
          if (syncedMatches.isNotEmpty) {
            _putCandidatesCache(trackId, allCandidates);
            if (durationSeconds > 0) {
              syncedMatches.sort((a, b) {
                final durA = ((a['duration'] as num?)?.toInt() ?? 0);
                final durB = ((b['duration'] as num?)?.toInt() ?? 0);
                return (durA - durationSeconds).abs().compareTo((durB - durationSeconds).abs());
              });
              final bestDiff = (((syncedMatches.first['duration'] as num?)?.toInt() ?? 0) - durationSeconds).abs();
              if (bestDiff <= 10) {
                final best = syncedMatches.first;
                final rawLrc = best['syncedLyrics'] as String;
                final dual = buildDualLyrics(rawLrc);
                final state = LyricsState.loaded(rawLrc, dualLyrics: dual);
                _putMemoryCache(trackId, state);
                final candDur = ((best['duration'] as num?)?.toInt() ?? durationSeconds);
                _savePersistentCache(trackId, rawLrc, dual, durationSeconds: candDur);
                AppLogger.log('LyricsClient', 'Instant synced LRC hit for "$title" using candidate "$cand" (diff: ${bestDiff}s)');
                return state;
              }
            } else {
              final best = syncedMatches.first;
              final rawLrc = best['syncedLyrics'] as String;
              final dual = buildDualLyrics(rawLrc);
              final state = LyricsState.loaded(rawLrc, dualLyrics: dual);
              _putMemoryCache(trackId, state);
              _savePersistentCache(trackId, rawLrc, dual, durationSeconds: durationSeconds);
              return state;
            }
          }
        }

        // Tier 1.5: If no synced lyrics yet, retry track_name alone
        final hasSyncedSoFar = allCandidates.any((c) => (c['syncedLyrics'] as String?)?.trim().isNotEmpty == true);
        if (!hasSyncedSoFar && primaryArtist.isNotEmpty) {
          try {
            final uriAlt = Uri.parse('https://lrclib.net/api/search').replace(queryParameters: {
              'track_name': cand,
            });
            final resAlt = await _http.get(uriAlt, headers: {'User-Agent': _userAgent}).timeout(const Duration(seconds: 5));
            if (resAlt.statusCode == 200) {
              final List dataAlt = json.decode(resAlt.body);
              allCandidates.addAll(dataAlt.whereType<Map<String, dynamic>>());
            }
          } catch (e) {
            AppLogger.debug('LyricsClient', 'Handled exception: $e');
          }
        }
      } catch (e) {
        AppLogger.log('LyricsClient', 'LRCLIB Step 1 search notice for "$cand": $e');
      }
    }

    // Step 2: Fallback query search across candidates if no synced lyrics found yet
    final hasSynced = allCandidates.any((c) => (c['syncedLyrics'] as String?)?.trim().isNotEmpty == true);
    if (!hasSynced) {
      for (final cand in titleCandidates.take(2)) {
        bool foundInUri2 = false;
        try {
          final uri2 = Uri.parse('https://lrclib.net/api/search').replace(queryParameters: {
            'q': '$cand $primaryArtist'.trim(),
          });
          final res2 = await _http.get(uri2, headers: {'User-Agent': _userAgent}).timeout(const Duration(seconds: 5));
          if (res2.statusCode == 200) {
            final List data = json.decode(res2.body);
            final valid2 = data.whereType<Map<String, dynamic>>().toList();
            allCandidates.addAll(valid2);
            foundInUri2 = valid2.any((c) =>
                (c['syncedLyrics'] as String?)?.trim().isNotEmpty == true &&
                LyricsSanitizer.isCandidateTitleCompatible(c, titleCandidates, primaryArtist: primaryArtist));
          }
        } catch (e) {
          AppLogger.log('LyricsClient', 'LRCLIB Step 2 query notice for "$cand": $e');
        }
        if (foundInUri2) break;

        try {
          final uri3 = Uri.parse('https://lrclib.net/api/search').replace(queryParameters: {
            'q': cand,
          });
          final res3 = await _http.get(uri3, headers: {'User-Agent': _userAgent}).timeout(const Duration(seconds: 5));
          if (res3.statusCode == 200) {
            final List data = json.decode(res3.body);
            final valid3 = data.whereType<Map<String, dynamic>>().toList();
            allCandidates.addAll(valid3);
            if (valid3.any((c) =>
                (c['syncedLyrics'] as String?)?.trim().isNotEmpty == true &&
                LyricsSanitizer.isCandidateTitleCompatible(c, titleCandidates, primaryArtist: primaryArtist))) {
              break;
            }
          }
        } catch (e) {
          AppLogger.debug('LyricsClient', 'Handled exception: $e');
        }
      }
    }

    // Cache candidates for duration re-selection
    _putCandidatesCache(trackId, allCandidates);

    // DURATION + TITLE SCORED CANDIDATE SELECTION FROM ACCUMULATED LRCLIB POOL
    final syncedCandidates = allCandidates.where((c) {
      final lrc = (c['syncedLyrics'] as String?)?.trim() ?? '';
      if (lrc.isEmpty) return false;
      if (!LyricsSanitizer.isCandidateTitleCompatible(c, titleCandidates, primaryArtist: primaryArtist)) {
        return false;
      }
      if (durationSeconds >= 60) {
        final lastTs = _getLastLyricTimestamp(lrc);
        if (lastTs > 0 && lastTs < durationSeconds * 0.40) return false;
      }
      return true;
    }).toList();

    if (syncedCandidates.isNotEmpty) {
      if (durationSeconds > 0) {
        syncedCandidates.sort((a, b) {
          final durA = ((a['duration'] as num?)?.toInt() ?? 0);
          final durB = ((b['duration'] as num?)?.toInt() ?? 0);
          return (durA - durationSeconds).abs().compareTo((durB - durationSeconds).abs());
        });
      }
      final best = syncedCandidates.first;
      final bestDiff = durationSeconds > 0
          ? (((best['duration'] as num?)?.toInt() ?? 0) - durationSeconds).abs()
          : 0;

      // Only accept if duration is unknown (0) or candidate matches within 25s tolerance
      if (durationSeconds <= 0 || bestDiff <= 25) {
        final rawLrc = best['syncedLyrics'] as String;
        final dual = buildDualLyrics(rawLrc);
        final state = LyricsState.loaded(rawLrc, dualLyrics: dual);
        _putMemoryCache(trackId, state);
        final candDur = ((best['duration'] as num?)?.toInt() ?? durationSeconds);
        _savePersistentCache(trackId, rawLrc, dual, durationSeconds: candDur);
        AppLogger.log('LyricsClient', 'Resolved synced LRC for "$title" (best diff: ${bestDiff}s)');
        return state;
      } else {
        AppLogger.log('LyricsClient', 'Skipping candidate lyrics for "$title": closest candidate duration delta (${bestDiff}s) exceeds 25s tolerance');
      }
    }

    // Step 3: YouTube Closed Captions / Timed Subtitles Fallback (real timestamps)
    final ytCaptionsLrc =
        await LyricsFallbackProviders.fetchYouTubeCaptionsMultiCandidate(
      trackId: trackId,
      title: titleCandidates.isNotEmpty ? titleCandidates.first : title,
      primaryArtist: primaryArtist,
    );
    if (ytCaptionsLrc != null && ytCaptionsLrc.trim().isNotEmpty) {
      final dual = buildDualLyrics(ytCaptionsLrc);
      final state = LyricsState.loaded(ytCaptionsLrc, dualLyrics: dual);
      _putMemoryCache(trackId, state);
      _savePersistentCache(trackId, ytCaptionsLrc, dual, durationSeconds: durationSeconds);
      AppLogger.log('LyricsClient', 'Resolved YouTube closed captions for "$title"');
      return state;
    }

    // Step 4: Backend /api/music/lyrics/synced (syncedlyrics multi-provider)
    final backendSyncedLrc =
        await LyricsFallbackProviders.fetchBackendSyncedLyrics(
      client: _http,
      title: titleCandidates.isNotEmpty ? titleCandidates.first : title,
      artist: primaryArtist,
    );
    if (backendSyncedLrc != null && backendSyncedLrc.trim().isNotEmpty) {
      final dual = buildDualLyrics(backendSyncedLrc);
      final state = LyricsState.loaded(backendSyncedLrc, dualLyrics: dual);
      _putMemoryCache(trackId, state);
      _savePersistentCache(trackId, backendSyncedLrc, dual, durationSeconds: durationSeconds);
      AppLogger.log('LyricsClient', 'Resolved backend syncedlyrics LRC for "$title"');
      return state;
    }

    // Step 5: LRCLIB plain lyrics -> JioSaavn plain -> Lyrics.ovh plain
    final plainCandidates = allCandidates
        .where((c) => (c['plainLyrics'] as String?)?.trim().isNotEmpty == true)
        .toList();

    if (plainCandidates.isNotEmpty) {
      if (durationSeconds > 0) {
        plainCandidates.sort((a, b) {
          final durA = ((a['duration'] as num?)?.toInt() ?? 0);
          final durB = ((b['duration'] as num?)?.toInt() ?? 0);
          return (durA - durationSeconds).abs().compareTo((durB - durationSeconds).abs());
        });
      }
      final bestPlain = plainCandidates.first['plainLyrics'] as String;
      final autoTimedLrc = plainLyricsToAutoTimedLrc(bestPlain, durationSeconds);
      final dual = buildDualLyrics(autoTimedLrc);
      final state = LyricsState.loaded(autoTimedLrc, dualLyrics: dual);
      _putMemoryCache(trackId, state);
      AppLogger.log('LyricsClient', 'Resolved LRCLIB plain lyrics for "$title" into auto-timed LRC (session-only)');
      return state;
    }

    final saavnPlain = await LyricsFallbackProviders.fetchJioSaavnPlainLyrics(
      client: _http,
      trackId: trackId,
      titleCandidates: titleCandidates,
      primaryArtist: primaryArtist,
    );
    if (saavnPlain != null && saavnPlain.isNotEmpty) {
      final autoTimedLrc = isLrc(saavnPlain)
          ? saavnPlain
          : plainLyricsToAutoTimedLrc(saavnPlain, durationSeconds);
      final dual = buildDualLyrics(autoTimedLrc);
      final state = LyricsState.loaded(autoTimedLrc, dualLyrics: dual);
      _putMemoryCache(trackId, state);
      if (isLrc(saavnPlain)) {
        _savePersistentCache(trackId, autoTimedLrc, dual, durationSeconds: durationSeconds);
      }
      AppLogger.log('LyricsClient', 'Resolved JioSaavn plain lyrics for "$title"');
      return state;
    }

    final ovhPlain = await LyricsFallbackProviders.fetchLyricsOvhPlain(
      client: _http,
      title: titleCandidates.isNotEmpty ? titleCandidates.first : title,
      artist: primaryArtist,
    );
    if (ovhPlain != null && ovhPlain.isNotEmpty) {
      final autoTimedLrc = plainLyricsToAutoTimedLrc(ovhPlain, durationSeconds);
      final dual = buildDualLyrics(autoTimedLrc);
      final state = LyricsState.loaded(autoTimedLrc, dualLyrics: dual);
      _putMemoryCache(trackId, state);
      AppLogger.log('LyricsClient', 'Resolved Lyrics.ovh plain lyrics for "$title" (session-only)');
      return state;
    }

    const notFoundState = LyricsState.notFound();
    _putMemoryCache(trackId, notFoundState);
    return notFoundState;
  }

  /// Selects the best duration-matched synced candidate within [maxDeltaSeconds].
  static Map<String, dynamic>? selectBestSyncedCandidate(
    List<Map<String, dynamic>> candidates,
    int targetDurationSeconds, {
    int maxDeltaSeconds = 12,
  }) {
    final syncedCandidates = candidates
        .where((c) => (c['syncedLyrics'] as String?)?.trim().isNotEmpty == true)
        .toList();
    if (syncedCandidates.isEmpty) return null;

    syncedCandidates.sort((a, b) {
      final durA = ((a['duration'] as num?)?.toInt() ?? 0);
      final durB = ((b['duration'] as num?)?.toInt() ?? 0);
      return (durA - targetDurationSeconds).abs().compareTo((durB - targetDurationSeconds).abs());
    });

    final best = syncedCandidates.first;
    final bestDiff = (((best['duration'] as num?)?.toInt() ?? targetDurationSeconds) - targetDurationSeconds).abs();
    if (bestDiff > maxDeltaSeconds) return null;
    return best;
  }

  /// Automatically re-selects candidate if the audio player's actual duration becomes
  /// known after playback starts and differs by > 4 seconds.
  Future<LyricsState?> reselectForActualDuration({
    required String trackId,
    required int actualDurationSeconds,
  }) async {
    final candidates = _candidatesCache[trackId];
    if (candidates == null || candidates.isEmpty) return null;

    final best = selectBestSyncedCandidate(candidates, actualDurationSeconds);
    if (best == null) return null;
    final bestDiff = (((best['duration'] as num?)?.toInt() ?? actualDurationSeconds) - actualDurationSeconds).abs();

    final rawLrc = best['syncedLyrics'] as String;
    final current = _memoryCache[trackId];

    // If candidate text is different, update state
    if (current?.lyrics != rawLrc) {
      final dual = buildDualLyrics(rawLrc);
      final newState = LyricsState.loaded(rawLrc, dualLyrics: dual);
      _putMemoryCache(trackId, newState);
      _savePersistentCache(trackId, rawLrc, dual, durationSeconds: actualDurationSeconds);
      AppLogger.log('LyricsClient', 'Reselected best-matching candidate for $trackId at duration ${actualDurationSeconds}s (diff: ${bestDiff}s)');
      return newState;
    }
    return null;
  }

  static void _indexForLyricSearch({
    required String trackId,
    required String title,
    required String artist,
    String? album,
    required int durationSeconds,
    required String coverUrl,
    required String source,
    required String language,
    required LyricsState state,
  }) {
    if (state.status != LyricsStatus.loaded) return;
    final text = state.lyrics ?? '';
    if (trackId.isEmpty || title.isEmpty || text.trim().isEmpty) return;
    final roman = state.dualLyrics?.englishLyrics;
    LyricsSearchService.instance.indexLyrics(
      TrackEntity(
        id: trackId,
        title: title,
        artist: artist,
        album: album ?? '',
        duration: durationSeconds,
        coverUrl: coverUrl,
        source: source.isNotEmpty ? source : 'saavn',
      ),
      text,
      romanizedLyrics: (roman != null && roman != text) ? roman : null,
      language: language,
    );
  }

  void _putMemoryCache(String trackId, LyricsState state) {
    if (_memoryCache.length >= _maxMemoryCacheSize) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
    _memoryCache[trackId] = state;
  }

  Future<void> _savePersistentCache(String trackId, String lrc, DualLyrics dual, {int durationSeconds = 0}) async {
    final meta = _trackMeta[trackId];
    if (meta != null) {
      _indexForLyricSearch(
        trackId: trackId,
        title: meta.title,
        artist: meta.artist,
        album: meta.album,
        durationSeconds: durationSeconds > 0 ? durationSeconds : meta.duration,
        coverUrl: meta.coverUrl,
        source: meta.source,
        language: meta.language,
        state: LyricsState.loaded(lrc, dualLyrics: dual),
      );
    }
    try {
      final box = await _getBox();
      if (box != null) {
        await box.put('lyrics_$trackId', {
          'status': 'loaded',
          'lyrics': lrc,
          'defaultLyrics': dual.defaultLyrics,
          'englishLyrics': dual.englishLyrics,
          'detectedScript': dual.detectedScript,
          'isSynced': dual.isSynced,
          'duration': durationSeconds,
        });
      }
    } catch (e) {
      AppLogger.debug('LyricsClient', 'Handled exception: $e');
    }
  }

  /// Clears in-memory and persistent cache
  Future<void> clearCache() async {
    _memoryCache.clear();
    _candidatesCache.clear();
    try {
      final box = await _getBox();
      await box?.clear();
    } catch (e) {
      AppLogger.debug('LyricsClient', 'Handled exception: $e');
    }
  }

  /// Retrieves user-adjusted lyrics sync offset (in milliseconds) for a given track.
  Future<int> getLyricsOffset(String trackId) async {
    try {
      final box = await _getBox();
      if (box != null) {
        return (box.get('offset_$trackId') as num?)?.toInt() ?? 0;
      }
    } catch (e) {
      AppLogger.debug('LyricsClient', 'Handled exception: $e');
    }
    return 0;
  }

  /// Persists user-adjusted lyrics sync offset (in milliseconds) for a given track.
  Future<void> saveLyricsOffset(String trackId, int offsetMs) async {
    try {
      final box = await _getBox();
      if (box != null) {
        if (offsetMs == 0) {
          await box.delete('offset_$trackId');
        } else {
          await box.put('offset_$trackId', offsetMs);
        }
      }
    } catch (e) {
      AppLogger.debug('LyricsClient', 'Handled exception: $e');
    }
  }
}
