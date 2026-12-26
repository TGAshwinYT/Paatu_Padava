import 'dart:math' as math;
import '../../domain/models/song.dart';
import '../../logic/lyrics/indic_romanizer.dart';
import 'lyrics_client.dart';

/// Parses enhanced-LRC inline word tags (`<mm:ss.xx>word`) into exact
/// [LyricWord] start/end durations without adding weight to `lyrics_client.dart`.
class LyricsWordTagParser {
  LyricsWordTagParser._();

  static final RegExp wordTagRegex = RegExp(r'<(\d+):(\d+(?:\.\d+)?)>');

  /// Extracts exact word timings from [bodyWithoutLineTags] if `<mm:ss.xx>` tags
  /// are present; returns an empty list for standard line-only LRC.
  static List<LyricWord> parseInlineWordTags(
    String bodyWithoutLineTags, {
    int headerOffsetMs = 0,
  }) {
    final matches = wordTagRegex.allMatches(bodyWithoutLineTags).toList();
    if (matches.isEmpty) return const [];

    final rawEntries = <({Duration start, String text})>[];
    for (int i = 0; i < matches.length; i++) {
      final m = matches[i];
      final min = int.tryParse(m.group(1)!) ?? 0;
      final sec = double.tryParse(m.group(2)!) ?? 0.0;
      final ms = math.max(0, ((min * 60 + sec) * 1000).toInt() - headerOffsetMs);
      final segEnd = (i + 1 < matches.length) ? matches[i + 1].start : bodyWithoutLineTags.length;
      final rawSeg = bodyWithoutLineTags.substring(m.end, segEnd);
      final cleanSeg = Song.sanitize(rawSeg).trim();
      if (cleanSeg.isEmpty) continue;
      rawEntries.add((start: Duration(milliseconds: ms), text: cleanSeg));
    }

    if (rawEntries.isEmpty) return const [];
    final words = <LyricWord>[];
    for (int i = 0; i < rawEntries.length; i++) {
      final cur = rawEntries[i];
      final nextStart = (i + 1 < rawEntries.length)
          ? rawEntries[i + 1].start
          : cur.start + const Duration(milliseconds: 500);
      final end = nextStart > cur.start
          ? nextStart
          : cur.start + const Duration(milliseconds: 120);
      final rom = IndicRomanizer.hasIndicScript(cur.text)
          ? IndicRomanizer.romanize(cur.text)
          : null;
      words.add(LyricWord(
        text: cur.text,
        romanizedText: rom,
        start: cur.start,
        end: end,
      ));
    }
    return words;
  }

  /// Adjusts the final tagged word's end timestamp to match the line's [lineEnd].
  static List<LyricWord> finalizeWithLineEnd(List<LyricWord> tagged, Duration lineEnd) {
    if (tagged.isEmpty) return tagged;
    final last = tagged.last;
    final clampedEnd = lineEnd > last.start ? lineEnd : last.end;
    if (clampedEnd == last.end) return tagged;
    return [
      ...tagged.sublist(0, tagged.length - 1),
      LyricWord(
        text: last.text,
        romanizedText: last.romanizedText,
        start: last.start,
        end: clampedEnd,
      ),
    ];
  }
}
