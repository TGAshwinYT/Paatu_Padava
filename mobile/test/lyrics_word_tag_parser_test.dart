import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/services/network/lyrics_client.dart';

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
  });
}
