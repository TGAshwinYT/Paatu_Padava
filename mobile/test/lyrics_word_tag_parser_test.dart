import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/network/lyrics_client.dart';
import 'package:paatu_padava_mobile/ui/widgets/lyrics/karaoke_line_text.dart';

void main() {
  test('LyricsClient.parseLrc parses enhanced-LRC <mm:ss.xx> inline word tags', () {
    const lrc = '[00:10.00]<00:10.00>Punchiri <00:10.80>thanchum <00:11.60>minnal\n'
        '[00:13.00]Next line';
    final lines = LyricsClient.parseLrc(lrc, durationSeconds: 180);

    expect(lines, isNotEmpty);
    final first = lines.firstWhere((l) => !l.isBgm);
    expect(first.words.length, equals(3));
    expect(first.words[0].text, equals('Punchiri'));
    expect(first.words[0].start, equals(const Duration(milliseconds: 10000)));
    expect(first.words[0].end, equals(const Duration(milliseconds: 10800)));
    expect(first.words[1].text, equals('thanchum'));
    expect(first.words[1].start, equals(const Duration(milliseconds: 10800)));
    expect(first.words[1].end, equals(const Duration(milliseconds: 11600)));
    expect(first.words[2].text, equals('minnal'));
    expect(first.words[2].start, equals(const Duration(milliseconds: 11600)));
    expect(first.words[2].end, equals(const Duration(milliseconds: 13000)));

    // True per-word progress: at 10.80s (word 0 complete, word 1 & 2 not started),
    // progress equals word 0's character share (8 / 22), not linear 0.8s/3.0s.
    final pAt1080 = KaraokeLineText.computeLineProgress(
      first,
      const Duration(milliseconds: 10800),
    );
    expect(pAt1080, closeTo(8 / 22, 0.01));
  });

  test('LyricsClient.parseLrc handles negative offset, out-of-order/zero-duration tags, and empty input', () {
    expect(LyricsClient.parseLrc(''), isEmpty);

    const malformedLrc = '[offset:-500]\n'
        '[00:10.00]<00:12.00>Out <00:10.50>Of <00:10.50>Order\n'
        '[bad:tag] Ignored line\n'
        '[00:15.00]Plain synced line';
    final lines = LyricsClient.parseLrc(malformedLrc, durationSeconds: 60);
    expect(lines, isNotEmpty);

    final plain = lines.lastWhere((l) => !l.isBgm);
    expect(plain.text, equals('Plain synced line'));
    expect(
      KaraokeLineText.computeLineProgress(plain, const Duration(seconds: 15)),
      inInclusiveRange(0.0, 1.0),
    );
  });
}
