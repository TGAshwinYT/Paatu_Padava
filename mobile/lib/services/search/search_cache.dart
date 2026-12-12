import '../../core/dsa/indic_phonetic_key.dart';
import '../storage/settings_manager.dart';
import 'search_models.dart';

class _SearchCacheEntry {
  final SearchResults results;
  final DateTime createdAt;
  _SearchCacheEntry(this.results) : createdAt = DateTime.now();
  bool get isExpired => DateTime.now().difference(createdAt).inMinutes > 15;
}

class SearchCache {
  static const int _maxEntries = 60;
  static final Map<String, _SearchCacheEntry> _cache = {};
  static final List<String> _lruOrder = [];
  static final Map<String, String> _soundKeyAliases = {};

  static String _buildScopeSuffix(String? language) {
    final prefLangs = SettingsManager.preferredLanguages.join(',');
    final langScope = (language == null || language.isEmpty || language.toLowerCase() == 'all')
        ? 'all'
        : language.toLowerCase();
    return '${langScope}__$prefLangs';
  }

  static String _buildSoundCacheKey(String query, String scopeSuffix) {
    final sound = IndicPhoneticKey.toStrictSoundKey(query);
    return sound.length >= 3 ? 'sk:${sound}__$scopeSuffix' : '';
  }

  static SearchResults? get(String query, {String? language}) {
    final scope = _buildScopeSuffix(language);
    final key = '${query.trim().toLowerCase()}__$scope';
    var resolvedKey = key;
    var entry = _cache[resolvedKey];
    if (entry == null) {
      final soundKey = _buildSoundCacheKey(query, scope);
      final alias = soundKey.isNotEmpty ? _soundKeyAliases[soundKey] : null;
      if (alias != null) {
        resolvedKey = alias;
        entry = _cache[resolvedKey];
      }
    }
    if (entry != null) {
      if (entry.isExpired) {
        _cache.remove(resolvedKey);
        _lruOrder.remove(resolvedKey);
        _soundKeyAliases.removeWhere((_, v) => v == resolvedKey);
        return null;
      }
      _lruOrder.remove(resolvedKey);
      _lruOrder.add(resolvedKey);
      return entry.results;
    }
    return null;
  }

  static void put(String query, SearchResults results, {String? language}) {
    if (results.isEmpty || results.hasError) return;
    if (results.songs.isEmpty && results.saavnSongs.isEmpty && results.ytSongs.isEmpty) return;

    final scope = _buildScopeSuffix(language);
    final key = '${query.trim().toLowerCase()}__$scope';
    if (_cache.containsKey(key)) {
      _lruOrder.remove(key);
    } else if (_lruOrder.length >= _maxEntries) {
      final oldest = _lruOrder.removeAt(0);
      _cache.remove(oldest);
      _soundKeyAliases.removeWhere((_, v) => v == oldest);
    }
    _cache[key] = _SearchCacheEntry(results);
    _lruOrder.add(key);

    final soundKey = _buildSoundCacheKey(query, scope);
    if (soundKey.isNotEmpty) {
      _soundKeyAliases[soundKey] = key;
    }
  }

  static void clear() {
    _cache.clear();
    _lruOrder.clear();
    _soundKeyAliases.clear();
  }
}
