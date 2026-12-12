import '../../logic/lyrics/indic_romanizer.dart';

/// Compact cross-script phonetic key generator for Tanglish/Manglish/Hinglish
/// music search. Maps variant spellings like "punjiri" and "punchiri" (or
/// native Indic Unicode scripts) to the exact same canonical sound key.
class IndicPhoneticKey {
  IndicPhoneticKey._();

  static final RegExp _nonAlphaNum = RegExp(r'[^a-z0-9\s]+');
  static final RegExp _multiSpace = RegExp(r'\s+');

  /// Strict phonetic key for ranking & cache aliasing.
  /// Unifies true transliteration equivalents (c/ch/j, th/dh, ph/bh, zh/z)
  /// while keeping d/t/th, p/b, and long/short vowels distinct so pairs like
  /// kadal/kathal, mari/maari, vali/vaali, pan/ban, bala/pala, tamil/damil
  /// never collide.
  static String toStrictSoundKey(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return '';
    final latin = IndicRomanizer.hasIndicScript(trimmed)
        ? IndicRomanizer.romanize(trimmed)
        : trimmed;
    final cleaned = latin
        .toLowerCase()
        .replaceAll(_nonAlphaNum, ' ')
        .replaceAll(_multiSpace, ' ')
        .trim();
    if (cleaned.isEmpty) return '';
    return cleaned
        .split(' ')
        .map(_encodeStrictWord)
        .where((k) => k.isNotEmpty)
        .join(' ');
  }

  static String _encodeStrictWord(String w) {
    if (w.isEmpty) return '';
    final sb = StringBuffer();
    int i = 0;
    while (i < w.length) {
      final two = i + 1 < w.length ? w.substring(i, i + 2) : '';
      if (two == 'ch') {
        sb.write('j');
        i += 2;
        continue;
      }
      if (two == 'dh' || two == 'th') {
        sb.write('th');
        i += 2;
        continue;
      }
      if (two == 'bh' || two == 'ph') {
        sb.write('bh');
        i += 2;
        continue;
      }
      if (two == 'zh') {
        sb.write('z');
        i += 2;
        continue;
      }
      final ch = w[i];
      if (ch == 'c' || ch == 'j') {
        sb.write('j');
      } else if (ch == 'w') {
        sb.write('v');
      } else if (ch == 'q') {
        sb.write('k');
      } else {
        sb.write(ch);
      }
      i++;
    }
    return sb.toString();
  }

  /// Converts [text] (native Indic or Latin) into a normalized phonetic key.
  /// Spaces between words are preserved as single spaces.
  static String toSoundKey(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return '';

    final latin = IndicRomanizer.hasIndicScript(trimmed)
        ? IndicRomanizer.romanize(trimmed)
        : trimmed;

    final cleaned = latin
        .toLowerCase()
        .replaceAll(_nonAlphaNum, ' ')
        .replaceAll(_multiSpace, ' ')
        .trim();
    if (cleaned.isEmpty) return '';

    final words = cleaned.split(' ');
    final out = <String>[];
    for (final w in words) {
      final key = _encodeWord(w);
      if (key.isNotEmpty) out.add(key);
    }
    return out.join(' ');
  }

  /// Returns sorted unique word-level sound keys for order-independent matching.
  static List<String> toTokenKeys(String text) {
    final key = toSoundKey(text);
    if (key.isEmpty) return const [];
    final tokens = key.split(' ').where((t) => t.isNotEmpty).toSet().toList();
    tokens.sort();
    return tokens;
  }

  /// Bounded Damerau-Levenshtein distance <= 1 check on two sound keys.
  static bool isNearSoundMatch(String a, String b) {
    if (a == b) return true;
    final lenDiff = (a.length - b.length).abs();
    if (lenDiff > 1 || a.length < 4 || b.length < 4) return false;

    int i = 0;
    int j = 0;
    int edits = 0;
    while (i < a.length && j < b.length) {
      if (a[i] == b[j]) {
        i++;
        j++;
        continue;
      }
      edits++;
      if (edits > 1) return false;
      if (a.length == b.length &&
          i + 1 < a.length &&
          j + 1 < b.length &&
          a[i] == b[j + 1] &&
          a[i + 1] == b[j]) {
        i += 2;
        j += 2;
      } else if (a.length > b.length) {
        i++;
      } else if (b.length > a.length) {
        j++;
      } else {
        i++;
        j++;
      }
    }
    if (i < a.length || j < b.length) edits++;
    return edits <= 1;
  }

  static String _encodeWord(String w) {
    if (w.isEmpty) return '';
    final sb = StringBuffer();
    int i = 0;
    String lastChar = '';

    void emit(String c, {bool collapse = true}) {
      if (!collapse || c != lastChar) {
        sb.write(c);
        lastChar = c;
      }
    }

    while (i < w.length) {
      final two = i + 1 < w.length ? w.substring(i, i + 2) : '';
      if (two == 'ch' || two == 'sh') {
        emit(two == 'ch' ? 'j' : 's');
        i += 2;
        continue;
      }
      if (two == 'th' || two == 'dh') {
        emit('t');
        i += 2;
        continue;
      }
      if (two == 'ph' || two == 'bh') {
        emit('p');
        i += 2;
        continue;
      }
      if (two == 'kh' || two == 'gh') {
        emit('k');
        i += 2;
        continue;
      }
      if (two == 'zh') {
        emit('l');
        i += 2;
        continue;
      }
      if (two == 'ei' || two == 'ai') {
        emit('a');
        i += 2;
        continue;
      }
      if (two == 'ou' || two == 'au') {
        emit('u');
        i += 2;
        continue;
      }

      final ch = w[i];
      switch (ch) {
        case 'c':
        case 'j':
          emit('j');
        case 'd':
        case 't':
          emit('t');
        case 'b':
        case 'p':
        case 'f':
          emit('p');
        case 'g':
        case 'k':
        case 'q':
          emit('k');
        case 'z':
        case 'l':
          emit('l');
        case 'v':
        case 'w':
          emit('v');
        case 'e':
        case 'a':
          emit('a');
        case 'y':
        case 'i':
          emit('i');
        case 'o':
        case 'u':
          emit('u');
        case 'h':
          // Drop silent/aspirated 'h' when preceded by a consonant.
          if (i == 0) emit('h');
        default:
          final isDigit = ch.codeUnitAt(0) >= 48 && ch.codeUnitAt(0) <= 57;
          emit(ch, collapse: !isDigit);
      }
      i++;
    }
    return sb.toString();
  }
}
