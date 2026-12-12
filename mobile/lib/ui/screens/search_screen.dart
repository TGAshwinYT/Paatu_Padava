import 'dart:async';
import 'package:flutter/material.dart';
import '../../domain/models/song.dart';
import '../../domain/models/search_results_state.dart';
export '../../domain/models/search_results_state.dart';
import '../../services/platform/app_logger.dart';
import '../../services/platform/error_handler.dart';
import '../../services/storage/search_history_manager.dart';
import '../../services/storage/favorites_manager.dart';
import '../../services/storage/download_manager.dart';
import '../../services/search/fuzzy_search_service.dart';
import '../../services/search/search_service.dart';
import '../../logic/stream_resolver.dart';
import '../../logic/search_query_planner.dart';
import '../../core/dsa/prefix_trie.dart';
import '../theme/app_theme.dart';
import '../widgets/search/search_constants.dart';
import '../widgets/search/search_header_bar.dart';
import '../widgets/search/search_body_content.dart';

class SearchScreen extends StatefulWidget {
  final ValueNotifier<String>? externalQueryNotifier;
  const SearchScreen({super.key, this.externalQueryNotifier});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ValueNotifier<bool> _isSearchActiveNotifier = ValueNotifier<bool>(false);
  Timer? _typeaheadDebounceTimer, _libraryDebounceTimer, _prefetchTimer;
  int _searchRequestId = 0;

  // 3-State Progressive Search Notifiers
  final ValueNotifier<bool> _isSearchingNotifier = ValueNotifier<bool>(false), _isInitialLoadingNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _hasSearchedNotifier = ValueNotifier<bool>(false), _canPopNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<List<Song>> _localMatchesNotifier = ValueNotifier<List<Song>>([]);
  final ValueNotifier<List<Map<String, dynamic>>> _matchingAlbumsNotifier = ValueNotifier<List<Map<String, dynamic>>>([]);
  final ValueNotifier<List<TypeaheadSuggestion>> _entitySuggestionsNotifier = ValueNotifier<List<TypeaheadSuggestion>>([]);
  final ValueNotifier<List<String>> _suggestionsNotifier = ValueNotifier<List<String>>([]);
  final ValueNotifier<SearchResultsState> _resultsNotifier = ValueNotifier<SearchResultsState>(const SearchResultsState());
  final PrefixTrie<String> _localSearchTrie = PrefixTrie<String>();

  void _updateCanPop() {
    final hasActiveSearch = _isSearchActiveNotifier.value || _hasSearchedNotifier.value || _searchController.text.isNotEmpty;
    final canPop = !hasActiveSearch;
    if (_canPopNotifier.value != canPop) _canPopNotifier.value = canPop;
  }

  @override
  void initState() {
    super.initState();
    FuzzySearchService.ensureInitializedAsync();
    _initTrie();
    SearchHistoryManager.historyNotifier.addListener(_onHistoryQueryAdded);
    for (final l in [SearchHistoryManager.recentSongsNotifier, FavoritesManager.favoritesNotifier, DownloadManager.downloadedSongsNotifier]) { l.addListener(_scheduleLibrarySync); }
    _searchFocusNode.addListener(() {
      if (_searchFocusNode.hasFocus && !_isSearchActiveNotifier.value) { _isSearchActiveNotifier.value = true; _updateCanPop(); }
    });
    widget.externalQueryNotifier?.addListener(_onExternalQuery);
    if ((widget.externalQueryNotifier?.value ?? '').isNotEmpty) { WidgetsBinding.instance.addPostFrameCallback((_) => _onExternalQuery()); }
  }
  void _onExternalQuery() => _triggerCategorySearch(widget.externalQueryNotifier?.value ?? '');
  void _scheduleLibrarySync() { _libraryDebounceTimer?.cancel(); _libraryDebounceTimer = Timer(const Duration(milliseconds: 300), () { if (mounted) Future.microtask(() => _updateTrieWithLibrary()); }); }

  void _initTrie() {
    FuzzySearchService.registerCandidates(SearchConstants.trendingArtists);
    _updateTrieWithLibrary();
  }

  int _lastHistoryCount = 0;

  void _onHistoryQueryAdded() {
    final recent = SearchHistoryManager.historyNotifier.value;
    if (recent.length < _lastHistoryCount || recent.isEmpty) {
      _lastHistoryCount = recent.length;
      _updateTrieWithLibrary();
      return;
    }
    _lastHistoryCount = recent.length;
    if (recent.isNotEmpty) {
      final latest = recent.first;
      final clean = SearchQueryPlanner.cleanTitle(latest).trim();
      if (clean.length >= 2) {
        _localSearchTrie.insert(clean, weight: 130);
        FuzzySearchService.registerCandidates([latest]);
      }
    }
  }

  void _updateTrieWithLibrary() {
    final recent = SearchHistoryManager.historyNotifier.value;
    _lastHistoryCount = recent.length;
    _localSearchTrie.clear();
    final seen = <String>{};
    void addTerm(String? term, int weight) {
      if (term == null) return;
      final clean = SearchQueryPlanner.cleanTitle(term).trim();
      if (clean.length >= 2 && seen.add(clean.toLowerCase())) _localSearchTrie.insert(clean, weight: weight);
    }

    final saved = [...DownloadManager.downloadedSongsNotifier.value, ...FavoritesManager.favoritesNotifier.value];
    final boundedSaved = saved.take(100).toList();
    for (int i = 0; i < boundedSaved.length; i++) { addTerm(boundedSaved[i].title, 150 - (i % 20)); addTerm(boundedSaved[i].primaryArtist, 140 - (i % 20)); }
    for (int i = 0; i < recent.length; i++) { addTerm(recent[i], 130 - i); }
    final recentSongs = SearchHistoryManager.recentSongsNotifier.value.take(50).toList();
    for (int i = 0; i < recentSongs.length; i++) { addTerm(recentSongs[i].title, 110 - i); }
    for (int i = 0; i < SearchConstants.trendingArtists.length; i++) { addTerm(SearchConstants.trendingArtists[i], 90 - i); }
    for (int i = 0; i < SearchConstants.browseCategories.length; i++) { addTerm(SearchConstants.browseCategories[i]['title'] as String?, 70 - i); }

    FuzzySearchService.registerCandidates(recent);
    final allLocal = [...boundedSaved, ...recentSongs];
    if (allLocal.isNotEmpty) FuzzySearchService.registerSongs(allLocal, isLibrary: true);
    SearchService.clearTypeaheadCache();
  }

  @override
  void dispose() {
    widget.externalQueryNotifier?.removeListener(_onExternalQuery);
    _searchFocusNode.dispose();
    _isSearchActiveNotifier.dispose();
    _canPopNotifier.dispose();
    SearchHistoryManager.historyNotifier.removeListener(_onHistoryQueryAdded);
    for (final l in [SearchHistoryManager.recentSongsNotifier, FavoritesManager.favoritesNotifier, DownloadManager.downloadedSongsNotifier]) { l.removeListener(_scheduleLibrarySync); }
    _searchController.dispose();
    _typeaheadDebounceTimer?.cancel();
    _libraryDebounceTimer?.cancel();
    _prefetchTimer?.cancel();
    for (final n in [_isSearchingNotifier, _isInitialLoadingNotifier, _hasSearchedNotifier, _localMatchesNotifier, _matchingAlbumsNotifier, _entitySuggestionsNotifier, _suggestionsNotifier, _resultsNotifier]) { n.dispose(); }
    super.dispose();
  }

  void _resetSearchState() {
    ++_searchRequestId;
    _hasSearchedNotifier.value = _isSearchingNotifier.value = _isInitialLoadingNotifier.value = false;
    _localMatchesNotifier.value = [];
    _matchingAlbumsNotifier.value = [];
    _entitySuggestionsNotifier.value = [];
    _suggestionsNotifier.value = [];
    _resultsNotifier.value = const SearchResultsState();
    _updateCanPop();
  }

  void _exitActiveSearch() {
    _typeaheadDebounceTimer?.cancel();
    ++_searchRequestId;
    _searchFocusNode.unfocus();
    _searchController.clear();
    _isSearchActiveNotifier.value = false;
    _resetSearchState();
    _updateCanPop();
  }

  void _onQueryChanged(String query) {
    if (!_isSearchActiveNotifier.value) _isSearchActiveNotifier.value = true;
    _updateCanPop();
    _typeaheadDebounceTimer?.cancel();
    final clean = query.trim();
    if (clean.isEmpty) {
      _resetSearchState();
      return;
    }

    _hasSearchedNotifier.value = false;
    _localMatchesNotifier.value = [];
    _matchingAlbumsNotifier.value = [];
    _entitySuggestionsNotifier.value = CatalogVocabularyService.queryEntities(clean, limit: 6);

    final lower = clean.toLowerCase();
    final instant = _localSearchTrie.findByPrefix(clean, limit: 5).map((m) => m.term).toList();
    _suggestionsNotifier.value = instant.isNotEmpty
        ? instant
        : (_suggestionsNotifier.value.where((s) => s.toLowerCase().contains(lower)).isNotEmpty
            ? _suggestionsNotifier.value.where((s) => s.toLowerCase().contains(lower)).toList()
            : [clean, if (!lower.contains(' song')) '$clean songs', if (!lower.contains(' hit')) '$clean hits']);

    _typeaheadDebounceTimer = Timer(const Duration(milliseconds: 180), () {
      void applyBundle(SearchTypeaheadBundle b) {
        if (mounted && _searchController.text.trim() == clean && !_hasSearchedNotifier.value) {
          if (b.completions.isNotEmpty) {
            _suggestionsNotifier.value = b.completions;
            _prefetchTimer?.cancel();
            final topSuggestion = b.completions.first;
            _prefetchTimer = Timer(const Duration(milliseconds: 400), () {
              if (!mounted || _hasSearchedNotifier.value) return;
              SearchService.prefetchTopSuggestion(topSuggestion);
            });
          }
          if (b.songs.isNotEmpty) _localMatchesNotifier.value = b.songs;
          if (b.albums.isNotEmpty) _matchingAlbumsNotifier.value = b.albums;
          if (b.entities.isNotEmpty) _entitySuggestionsNotifier.value = b.entities;
        }
      }
      SearchService.getTypeaheadBundle(clean, localTrie: _localSearchTrie, limit: 5, onPartial: applyBundle)
          .then(applyBundle)
          .catchError((e, stack) => AppLogger.log('SearchScreen', 'Typeahead fetch error: $e', level: LogLevel.warn));
    });
  }

  static bool _sameEntities(List<Map<String, dynamic>> a, List<Map<String, dynamic>> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if ((a[i]['id'] ?? a[i]['name'] ?? a[i]['title']) != (b[i]['id'] ?? b[i]['name'] ?? b[i]['title'])) return false;
    }
    return true;
  }

  Future<void> _executeSearch(String query, {bool saveHistory = true, bool forceExactQuery = false}) async {
    _typeaheadDebounceTimer?.cancel();
    _prefetchTimer?.cancel();
    final clean = query.trim();
    if (clean.isEmpty) return;
    if (!_isSearchActiveNotifier.value) _isSearchActiveNotifier.value = true;
    if (saveHistory && clean.isNotEmpty) SearchHistoryManager.addQuery(clean);

    _searchFocusNode.unfocus();
    _hasSearchedNotifier.value = true;
    _updateCanPop();

    // SWR Instant Cache Check: Symmetric lookup with explicit language
    final intent = SearchService.understandQuery(clean.toLowerCase());
    final effectiveLang = intent.explicitLanguage;
    final cached = forceExactQuery ? null : (SearchCache.get(clean, language: effectiveLang) ?? SearchCache.get(clean));
    bool hasCachedResults = false;
    if (cached != null && cached.songs.isNotEmpty) {
      hasCachedResults = true;
      _resultsNotifier.value = SearchResultsState(
        topResult: cached.topResult, songs: cached.songs, ytSongs: cached.ytSongs, saavnSongs: cached.saavnSongs,
        audiusSongs: cached.audiusSongs, albums: cached.albums, artists: cached.artists, playlists: cached.playlists,
        didYouMean: cached.didYouMean, autoCorrectedFrom: cached.autoCorrectedFrom, autoCorrectedTo: cached.autoCorrectedTo,
      );
      _isInitialLoadingNotifier.value = false;
    } else {
      _resultsNotifier.value = const SearchResultsState(); _isInitialLoadingNotifier.value = true;
    }
    _isSearchingNotifier.value = true;

    final currentRequestId = ++_searchRequestId;

    try {
      final isLikelyUrl = clean.startsWith('http://') || clean.startsWith('https://') ||
          clean.contains('youtu.be') || clean.contains('youtube.com') || clean.contains('saavn.com');

      if (isLikelyUrl) {
        final direct = await SearchService.resolveDirectUrlOrEntity(clean);
        if (direct != null) {
          if (!mounted || currentRequestId != _searchRequestId) return;
          final tracks = (direct['tracks'] as List<Song>?) ?? <Song>[];
          _resultsNotifier.value = SearchResultsState(
            ytSongs: tracks, songs: tracks,
            topResult: {'type': direct['type'], 'id': direct['id'], 'title': direct['title'], 'subtitle': direct['subtitle'], 'image': direct['image']},
          );
          _isSearchingNotifier.value = _isInitialLoadingNotifier.value = false;
          if (tracks.isNotEmpty) DefaultStreamResolver.prewarmSongs(tracks, limit: 3);
          return;
        }
      }

      await for (final unified in SearchService.searchProgressive(clean, language: effectiveLang, precomputedIntent: intent, limit: 25, forceExactQuery: forceExactQuery)) {
        if (!mounted || currentRequestId != _searchRequestId) return;
        if (unified.isCached && unified.songs.isNotEmpty) {
          hasCachedResults = true;
          _resultsNotifier.value = SearchResultsState(
            topResult: unified.topResult, songs: unified.songs, ytSongs: unified.ytSongs, saavnSongs: unified.saavnSongs,
            audiusSongs: unified.audiusSongs, albums: unified.albums, artists: unified.artists, playlists: unified.playlists,
            didYouMean: unified.didYouMean, autoCorrectedFrom: unified.autoCorrectedFrom, autoCorrectedTo: unified.autoCorrectedTo,
          );
          _isInitialLoadingNotifier.value = false;
          continue;
        }
        if (hasCachedResults && !unified.isFinal &&
            _resultsNotifier.value.songs.isNotEmpty && unified.songs.length < _resultsNotifier.value.songs.length) {
          continue;
        }

        if (hasCachedResults && (unified.songs.isEmpty || unified.error != null)) {
          if (unified.error != null && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't refresh, showing saved results"), duration: Duration(seconds: 2)));
          }
          break;
        }

        final current = _resultsNotifier.value;
        final isSameSongs = current.songs.length == unified.songs.length &&
            List.generate(current.songs.length, (i) => current.songs[i].id == unified.songs[i].id).every((x) => x);
        final sameTop = (current.topResult == null && unified.topResult == null) ||
            (current.topResult?['id'] == unified.topResult?['id'] && current.topResult?['type'] == unified.topResult?['type']);
        final sameErr = (current.error == null && unified.error == null) ||
            (current.error?.errorCode == unified.error?.errorCode && current.error?.userMessage == unified.error?.userMessage);
        final isFullyIdentical = isSameSongs && sameTop && sameErr &&
            current.didYouMean == unified.didYouMean &&
            current.autoCorrectedTo == unified.autoCorrectedTo &&
            _sameEntities(current.albums, unified.albums) &&
            _sameEntities(current.artists, unified.artists) &&
            _sameEntities(current.playlists, unified.playlists);

        if (!hasCachedResults || !isFullyIdentical) {
          _resultsNotifier.value = SearchResultsState(
            topResult: unified.topResult, songs: isSameSongs ? current.songs : unified.songs, ytSongs: unified.ytSongs,
            saavnSongs: unified.saavnSongs, audiusSongs: unified.audiusSongs, albums: unified.albums, artists: unified.artists,
            playlists: unified.playlists, didYouMean: unified.didYouMean, autoCorrectedFrom: unified.autoCorrectedFrom,
            autoCorrectedTo: unified.autoCorrectedTo, error: unified.error, isOfflineResult: unified.isOfflineResult,
          );
        }
        if (unified.songs.isNotEmpty || unified.albums.isNotEmpty || unified.artists.isNotEmpty) { _isInitialLoadingNotifier.value = false; if (unified.songs.isNotEmpty) DefaultStreamResolver.prewarmSongs(unified.songs, limit: 3); }
      }
      if (mounted && currentRequestId == _searchRequestId) {
        _isSearchingNotifier.value = _isInitialLoadingNotifier.value = false;
        if (_resultsNotifier.value.songs.isNotEmpty) DefaultStreamResolver.prewarmSongs(_resultsNotifier.value.songs, limit: 3);
      }
    } catch (e, stack) {
      if (mounted && currentRequestId == _searchRequestId) {
        if (_resultsNotifier.value.isEmpty) {
          final offlineMatches = SearchService.searchDownloadedSongs(clean);
          _resultsNotifier.value = offlineMatches.isNotEmpty
              ? SearchResultsState(songs: offlineMatches, isOfflineResult: true)
              : SearchResultsState(error: ErrorHandler.resolve(e, stackTrace: stack, context: 'SearchScreen._executeSearch'));
        } else { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't refresh, showing saved results"), duration: Duration(seconds: 2))); }
        _isSearchingNotifier.value = _isInitialLoadingNotifier.value = false;
      }
    }
  }
  void _triggerCategorySearch(String query) {
    final clean = query.trim();
    if (clean.isEmpty) return;
    if (!_isSearchActiveNotifier.value) _isSearchActiveNotifier.value = true;
    _searchController.text = clean;
    _searchController.selection = TextSelection.collapsed(offset: clean.length);
    _executeSearch(clean, saveHistory: true);
  }

  void _searchExactQuery(String query) => _triggerCategorySearch(SearchQueryPlanner.forExactQuery(query));

  void _recordSearchResultClick([Song? song]) {
    final clean = _searchController.text.trim();
    if (clean.isNotEmpty) SearchHistoryManager.addQuery(clean);
    if (song != null) { SearchHistoryManager.addSong(song); SearchService.recordSearchClick(song, query: clean); }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: _canPopNotifier,
      builder: (context, canPop, _) => PopScope(
        canPop: canPop,
        onPopInvokedWithResult: (didPop, result) { if (!didPop && !canPop) _exitActiveSearch(); },
        child: Scaffold(
          backgroundColor: AppColors.bgDark,
          body: SafeArea(
            child: ValueListenableBuilder<bool>(
              valueListenable: _isSearchActiveNotifier,
              builder: (context, isSearchActive, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SearchHeaderBar(
                    isSearchActive: isSearchActive,
                    controller: _searchController,
                    focusNode: _searchFocusNode,
                    onEnterActiveSearch: () {
                      if (!_isSearchActiveNotifier.value) _isSearchActiveNotifier.value = true;
                      _searchFocusNode.requestFocus(); _updateCanPop();
                    },
                    onExitActiveSearch: _exitActiveSearch,
                    onChanged: _onQueryChanged,
                    onSubmitted: (q) => _executeSearch(q, saveHistory: true),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: _hasSearchedNotifier,
                    builder: (context, hasSearched, _) => ValueListenableBuilder<bool>(
                      valueListenable: _isSearchingNotifier,
                      builder: (context, isSearching, _) => (!isSearching || !hasSearched)
                          ? const SizedBox(height: 2)
                          : const LinearProgressIndicator(minHeight: 2, color: AppColors.electricCyan, backgroundColor: Colors.transparent),
                    ),
                  ),
                  Expanded(
                    child: SearchBodyContent(
                      searchController: _searchController,
                      hasSearchedNotifier: _hasSearchedNotifier,
                      isInitialLoadingNotifier: _isInitialLoadingNotifier,
                      localMatchesNotifier: _localMatchesNotifier,
                      matchingAlbumsNotifier: _matchingAlbumsNotifier,
                      entitySuggestionsNotifier: _entitySuggestionsNotifier,
                      suggestionsNotifier: _suggestionsNotifier,
                      resultsNotifier: _resultsNotifier,
                      onTriggerCategorySearch: _triggerCategorySearch,
                      onSearchExactQuery: _searchExactQuery,
                      onForceExactSearch: (q) => _executeSearch(q, saveHistory: true, forceExactQuery: true),
                      onQueryChanged: _onQueryChanged,
                      onExecuteSearch: _executeSearch,
                      onRecordSearchResultClick: _recordSearchResultClick,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
