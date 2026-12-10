import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/search/search_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/cover_art_image.dart';

/// Dedicated BloomeeTunes/Spotify-style Desktop Search view with Top Result + Songs split.
class DesktopSearchView extends StatefulWidget {
  final ValueNotifier<String> queryNotifier;
  const DesktopSearchView({super.key, required this.queryNotifier});

  @override
  State<DesktopSearchView> createState() => _DesktopSearchViewState();
}

class _DesktopSearchViewState extends State<DesktopSearchView> {
  List<Song> _songs = const [];
  bool _loading = false;
  String _lastQuery = '';

  @override
  void initState() {
    super.initState();
    widget.queryNotifier.addListener(_onQuery);
    if (widget.queryNotifier.value.trim().isNotEmpty) {
      _runSearch(widget.queryNotifier.value);
    }
  }

  @override
  void dispose() {
    widget.queryNotifier.removeListener(_onQuery);
    super.dispose();
  }

  void _onQuery() {
    final q = widget.queryNotifier.value.trim();
    if (q.isEmpty) return;
    _runSearch(q);
  }

  Future<void> _runSearch(String q) async {
    setState(() {
      _loading = true;
      _lastQuery = q;
    });
    try {
      final results = await SearchService.searchSongsTab(q, limit: 25);
      if (mounted && _lastQuery == q) {
        setState(() {
          _songs = results;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
        child: _loading
            ? const Center(child: CircularProgressIndicator(color: AppColors.neonViolet, strokeWidth: 2.5))
            : _songs.isEmpty
                ? Center(
                    child: Text(
                      _lastQuery.isEmpty
                          ? 'Type in the top search bar (Ctrl+K) to find songs, artists, and albums.'
                          : 'No results found for "$_lastQuery".',
                      style: const TextStyle(color: AppColors.textMuted, fontSize: 14),
                    ),
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 4, child: _buildTopResult(_songs.first)),
                      const SizedBox(width: 24),
                      Expanded(flex: 6, child: _buildSongsList(_songs)),
                    ],
                  ),
      ),
    );
  }

  Widget _buildTopResult(Song top) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Top Result', style: TextStyle(color: AppColors.textWhite, fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 14),
        InkWell(
          borderRadius: BorderRadius.circular(18),
          mouseCursor: SystemMouseCursors.click,
          onTap: () => audioHandler.playSong(top, queue: _songs),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: AppColors.cardGradient,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CoverArtImage(song: top, width: 120, height: 120, borderRadius: BorderRadius.circular(14)),
                const SizedBox(height: 16),
                Text(top.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: AppColors.textWhite, fontSize: 22, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(top.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: AppColors.textSecondary, fontSize: 13.5)),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: () => audioHandler.playSong(top, queue: _songs),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Play Now'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSongsList(List<Song> songs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Songs', style: TextStyle(color: AppColors.textWhite, fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        Expanded(
          child: ListView.builder(
            itemCount: songs.length,
            itemExtent: 60.0,
            itemBuilder: (context, i) {
              final s = songs[i];
              return RepaintBoundary(
                child: InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => audioHandler.playSong(s, queue: songs),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        CoverArtImage(song: s, width: 44, height: 44, borderRadius: BorderRadius.circular(8)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: AppColors.textWhite, fontSize: 13.5, fontWeight: FontWeight.w600)),
                              Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Play Next',
                          icon: const Icon(Icons.playlist_play_rounded, color: AppColors.textSecondary, size: 20),
                          onPressed: () => audioHandler.insertNext(s),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
