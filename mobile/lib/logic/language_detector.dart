import '../data/catalog_artists_seed.dart';
import '../domain/models/song.dart';
import '../services/storage/settings_manager.dart';

/// Deterministic, on-device language inference and compatibility checks for
/// next-song recommendations (English, Tamil, Hindi, Telugu, Malayalam, Kannada, Punjabi).
class LanguageDetector {
  LanguageDetector._();

  static const Map<String, Set<String>> composerLanguagesMap = {
    'a r rahman': {'tamil', 'hindi', 'telugu', 'malayalam'},
    'ar rahman': {'tamil', 'hindi', 'telugu', 'malayalam'},
    'anirudh': {'tamil', 'hindi', 'telugu'},
    'anirudh ravichander': {'tamil', 'hindi', 'telugu'},
    'yuvan': {'tamil', 'telugu'},
    'yuvan shankar raja': {'tamil', 'telugu'},
    'harris jayaraj': {'tamil', 'telugu', 'hindi'},
    'ilaiyaraaja': {'tamil', 'telugu', 'malayalam', 'kannada', 'hindi'},
    'ilayaraja': {'tamil', 'telugu', 'malayalam', 'kannada', 'hindi'},
    'santhosh narayanan': {'tamil', 'telugu'},
    'gv prakash': {'tamil', 'telugu', 'hindi'},
    'gv prakash kumar': {'tamil', 'telugu', 'hindi'},
    'g v prakash kumar': {'tamil', 'telugu', 'hindi'},
    'd imman': {'tamil', 'telugu'},
    'imman': {'tamil', 'telugu'},
    'deva': {'tamil'},
    'vidyasagar': {'tamil', 'malayalam', 'telugu'},
    'hiphop tamizha': {'tamil'},
    'ghibran': {'tamil', 'telugu'},
    'sam cs': {'tamil', 'malayalam', 'telugu'},
    'm s viswanathan': {'tamil', 'malayalam'},
    'kv mahadevan': {'tamil', 'telugu'},
    'justin prabhakaran': {'tamil', 'malayalam', 'telugu'},
    'leon james': {'tamil', 'telugu'},
    'dhibu ninan thomas': {'tamil'},
    'sean roldan': {'tamil'},
    'keeravaani': {'telugu', 'hindi', 'tamil'},
    'm m keeravaani': {'telugu', 'hindi', 'tamil'},
    'thaman': {'telugu', 'tamil'},
    'thaman s': {'telugu', 'tamil'},
    'devi sri prasad': {'telugu', 'tamil', 'hindi'},
    'dsp': {'telugu', 'tamil', 'hindi'},
    'pritam': {'hindi'},
    'vishal shekhar': {'hindi'},
    'ajay atul': {'hindi', 'marathi'},
    'amit trivedi': {'hindi'},
    'sachin jigar': {'hindi'},
    'meet bros': {'hindi'},
    'shankar ehsaan loy': {'hindi', 'tamil'},
    'himesh reshammiya': {'hindi'},
    'anu malik': {'hindi'},
    'mithoon': {'hindi'},
    'sushin shyam': {'malayalam'},
    'shaan rahman': {'malayalam'},
    'deepak dev': {'malayalam'},
    'bijibal': {'malayalam'},
    'jassie gift': {'malayalam', 'tamil'},
    'jakes bejoy': {'malayalam', 'telugu', 'tamil'},
    'hesham abdul wahab': {'malayalam', 'telugu'},
  };

  static const Map<String, String> _regionalKeywords = {
    'bollywood': 'hindi',
    'kollywood': 'tamil',
    'tollywood': 'telugu',
    'mollywood': 'malayalam',
    'sandalwood': 'kannada',
    'punjabi': 'punjabi',
    'bhangra': 'punjabi',
  };

  static Map<String, Set<String>>? _artistLanguageIndex;

  static Map<String, Set<String>> get _artistLanguages {
    if (_artistLanguageIndex != null) return _artistLanguageIndex!;
    final map = <String, Set<String>>{};
    for (final entry in CatalogArtistsSeed.data) {
      final name = entry.name.trim().toLowerCase();
      final lang = normalizeLanguage(entry.language);
      if (name.isEmpty || lang == null) continue;
      map.putIfAbsent(name, () => <String>{}).add(lang);
    }
    _artistLanguageIndex = map;
    return map;
  }

  static String? normalizeLanguage(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim().toLowerCase();
    if (clean.isEmpty || clean == 'unknown' || clean == 'all') return null;
    if (clean == 'en' || clean.startsWith('eng')) return 'english';
    if (clean == 'ta' || clean.startsWith('tam')) return 'tamil';
    if (clean == 'hi' || clean == 'devanagari' || clean.startsWith('hin')) return 'hindi';
    if (clean == 'te' || clean.startsWith('tel')) return 'telugu';
    if (clean == 'ml' || clean.startsWith('mal')) return 'malayalam';
    if (clean == 'kn' || clean.startsWith('kan')) return 'kannada';
    if (clean == 'pa' || clean.startsWith('pun')) return 'punjabi';
    return clean;
  }

  static String? detectIndicScript(String text) {
    if (RegExp(r'[\u0B80-\u0BFF]').hasMatch(text)) return 'tamil';
    if (RegExp(r'[\u0900-\u097F]').hasMatch(text)) return 'hindi';
    if (RegExp(r'[\u0C00-\u0C7F]').hasMatch(text)) return 'telugu';
    if (RegExp(r'[\u0D00-\u0D7F]').hasMatch(text)) return 'malayalam';
    if (RegExp(r'[\u0C80-\u0CFF]').hasMatch(text)) return 'kannada';
    if (RegExp(r'[\u0A00-\u0A7F]').hasMatch(text)) return 'punjabi';
    return null;
  }

  static String _pickPreferredOrFirst(Set<String> langs) {
    for (final pref in SettingsManager.preferredLanguages) {
      final norm = normalizeLanguage(pref);
      if (norm != null && langs.contains(norm)) return norm;
    }
    return langs.first;
  }

  /// Infers the primary language of [song].
  /// Returns `'english'` for Latin-script tracks with no Indic script, artist,
  /// composer, or regional keyword match.
  static String inferSongLanguage(Song song, {bool fallbackToPreferred = false}) {
    final explicit = normalizeLanguage(song.language);
    if (explicit != null) return explicit;

    final titleScript = detectIndicScript(song.title);
    if (titleScript != null) return titleScript;

    final combined = '${song.title} ${song.artist} ${song.album}';
    final scriptLang = detectIndicScript(combined);
    if (scriptLang != null) return scriptLang;

    final artistLower = '${song.artist} ${song.composer ?? ''}'.toLowerCase();
    for (final entry in _artistLanguages.entries) {
      if (artistLower.contains(entry.key)) {
        return entry.value.length == 1
            ? entry.value.first
            : _pickPreferredOrFirst(entry.value);
      }
    }
    for (final entry in composerLanguagesMap.entries) {
      if (artistLower.contains(entry.key)) {
        return entry.value.length == 1
            ? entry.value.first
            : _pickPreferredOrFirst(entry.value);
      }
    }

    final lower = combined.toLowerCase();
    for (final entry in _regionalKeywords.entries) {
      if (lower.contains(entry.key)) return entry.value;
    }

    if (RegExp(r'[a-zA-Z0-9]').hasMatch('${song.title}${song.artist}')) {
      return 'english';
    }
    if (fallbackToPreferred && SettingsManager.preferredLanguages.isNotEmpty) {
      return normalizeLanguage(SettingsManager.preferredLanguages.first) ?? 'english';
    }
    return 'english';
  }

  /// Returns `true` if [candidate] is strictly compatible with [targetLang].
  static bool isLanguageCompatible(Song candidate, String targetLang) {
    final normTarget = normalizeLanguage(targetLang);
    if (normTarget == null) return true;

    final explicit = normalizeLanguage(candidate.language);
    if (explicit != null) return explicit == normTarget;

    final combined =
        '${candidate.title} ${candidate.artist} ${candidate.album}';
    final detected = detectIndicScript(combined);
    if (detected != null) {
      if (detected == 'hindi' && normTarget == 'marathi') {
        return true;
      }
      return detected == normTarget;
    }

    if (normTarget == 'english') {
      return inferSongLanguage(candidate) == 'english';
    }

    final artistAndComposer =
        '${candidate.artist} ${candidate.composer ?? ''}'.toLowerCase();
    var matchedKnownArtistOrComposer = false;
    for (final entry in _artistLanguages.entries) {
      if (artistAndComposer.contains(entry.key)) {
        matchedKnownArtistOrComposer = true;
        if (entry.value.contains(normTarget)) return true;
      }
    }

    for (final entry in composerLanguagesMap.entries) {
      if (artistAndComposer.contains(entry.key)) {
        matchedKnownArtistOrComposer = true;
        if (entry.value.contains(normTarget)) return true;
      }
    }

    final lower = combined.toLowerCase();
    var matchedRegionalKeyword = false;
    for (final entry in _regionalKeywords.entries) {
      if (lower.contains(entry.key)) {
        matchedRegionalKeyword = true;
        if (entry.value == normTarget) return true;
      }
    }
    if (lower.contains(normTarget)) return true;

    if (matchedKnownArtistOrComposer || matchedRegionalKeyword) {
      return false;
    }

    // Unknown/neutral metadata (e.g., YouTube tracks with no explicit language tag):
    // allow rather than wiping out recommendations under Same-Language Lock.
    return true;
  }
}
