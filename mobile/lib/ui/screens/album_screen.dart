import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../domain/models/song.dart';
import '../../services/audio/player_handler.dart';
import '../widgets/mini_player.dart';
import '../widgets/batch_download_button.dart';
import '../widgets/common/song_tile.dart';
import '../widgets/desktop/desktop_shell_scope.dart';
import '../widgets/desktop/desktop_track_table.dart';
import '../../logic/stream_resolver.dart';
import '../../data/repositories/song_repository.dart';
import '../theme/app_theme.dart';
import '../theme/app_dimensions.dart';

import 'package:paatu_padava_mobile/services/platform/app_logger.dart';

class AlbumScreen extends StatefulWidget {
  final String albumId;
  final String albumTitle;
  final String imageUrl;

  const AlbumScreen({
    Key? key,
    required this.albumId,
    required this.albumTitle,
    required this.imageUrl,
  }) : super(key: key);

  @override
  State<AlbumScreen> createState() => _AlbumScreenState();
}

class _AlbumScreenState extends State<AlbumScreen> {
  List<Song> _songs = [];
  bool _isLoading = true;
  late String _currentImageUrl;

  @override
  void initState() {
    super.initState();
    _currentImageUrl = widget.imageUrl;
    _loadAlbumDetails();
  }

  Future<void> _loadAlbumDetails() async {
    setState(() => _isLoading = true);

    try {
      final details = await SongRepository.getAlbumDetails(
        albumId: widget.albumId,
        albumTitle: widget.albumTitle,
      );

      if (details != null && mounted) {
        final img = details['image']?.toString() ?? '';
        if (img.isNotEmpty) {
          _currentImageUrl = img;
        }
        final rawSongs = details['songs'] as List<Song>? ?? <Song>[];
        final songs = rawSongs.map((s) {
          if (s.coverUrl.isEmpty || s.coverUrl.contains('default.jpg')) {
            return s.copyWith(coverUrl: _currentImageUrl);
          }
          return s;
        }).toList();

        if (mounted) {
          setState(() {
            _songs = songs;
            _isLoading = false;
          });
          if (songs.isNotEmpty) {
            DefaultStreamResolver.prewarmSongs(songs, limit: 3);
          }
          return;
        }
      }
    } catch (e) {
      AppLogger.debug('AlbumScreen', 'Handled exception: $e');
    }

    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = DesktopShellScope.maybeOf(context) != null;
    return Scaffold(
      backgroundColor: const Color(0xFF0D0B14),
      body: Stack(
        children: [
          SafeArea(
            top: false,
            bottom: false,
            child: CustomScrollView(
              slivers: [
                SliverAppBar(
                  expandedHeight: AppDimensions.isCompactHeight(context) ? 168.0 : 280.0,
                pinned: true,
                backgroundColor: const Color(0xFF161224),
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                  onPressed: () => Navigator.pop(context),
                ),
                flexibleSpace: FlexibleSpaceBar(
                  centerTitle: false,
                  titlePadding: const EdgeInsetsDirectional.only(start: 72, end: 24, bottom: 16),
                  title: Text(
                    widget.albumTitle,
                    textAlign: TextAlign.start,
                    maxLines: 3,
                    softWrap: true,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  background: Stack(
                    fit: StackFit.expand,
                    children: [
                      CachedNetworkImage(
                        imageUrl: _currentImageUrl.isNotEmpty ? _currentImageUrl : widget.imageUrl,
                        fit: BoxFit.cover,
                        memCacheWidth: 600,
                        memCacheHeight: 600,
                        errorWidget: (_, __, ___) => Container(color: const Color(0xFF1E293B)),
                      ),
                      Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              Colors.transparent,
                              const Color(0xFF0D0B14).withValues(alpha: 0.85),
                              const Color(0xFF0D0B14),
                            ],
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Action Buttons
              if (!_isLoading && _songs.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFA855F7),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            ),
                            icon: const Icon(Icons.play_arrow_rounded, size: 22),
                            label: const Text('Play Album', style: TextStyle(fontWeight: FontWeight.bold)),
                            onPressed: () {
                              final playbackCtx = PlaybackContext(
                                id: widget.albumId.isNotEmpty ? widget.albumId : widget.albumTitle,
                                title: widget.albumTitle,
                                type: 'album',
                                coverUrl: _currentImageUrl,
                              );
                              audioHandler.playSong(_songs.first, queue: _songs, context: playbackCtx);
                            },
                          ),
                          const SizedBox(width: 12),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white70,
                              side: BorderSide(color: Colors.white.withValues(alpha: 0.15)),
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            ),
                            icon: const Icon(Icons.shuffle_rounded, size: 18),
                            label: const Text('Shuffle'),
                            onPressed: () {
                              final playbackCtx = PlaybackContext(
                                id: widget.albumId.isNotEmpty ? widget.albumId : widget.albumTitle,
                                title: widget.albumTitle,
                                type: 'album',
                                coverUrl: _currentImageUrl,
                              );
                              final shuffled = List<Song>.from(_songs)..shuffle();
                              audioHandler.playSong(shuffled.first, queue: shuffled, context: playbackCtx);
                            },
                          ),
                          const SizedBox(width: 12),
                          BatchDownloadButton(songs: _songs, label: 'Download All'),
                        ],
                      ),
                    ),
                  ),
                ),

              // Songs List
              if (_isLoading)
                const SliverFillRemaining(
                  child: Center(
                    child: CircularProgressIndicator(color: Color(0xFFA855F7)),
                  ),
                )
              else if (_songs.isEmpty)
                const SliverFillRemaining(
                  child: Center(
                    child: Text('No tracks found in this album', style: TextStyle(color: Color(0xFF94A3B8))),
                  ),
                )
              else if (isDesktop) ...[
                SliverToBoxAdapter(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1480),
                      child: const DesktopTrackTableHeader(),
                    ),
                  ),
                ),
                SliverFixedExtentList(
                  itemExtent: 56,
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final song = _songs[index];
                      final effectiveSong =
                          (song.coverUrl.isEmpty ||
                                  song.coverUrl.contains('default.jpg'))
                              ? song.copyWith(coverUrl: _currentImageUrl)
                              : song;
                      final playbackCtx = PlaybackContext(
                        id: widget.albumId.isNotEmpty
                            ? widget.albumId
                            : widget.albumTitle,
                        title: widget.albumTitle,
                        type: 'album',
                        coverUrl: _currentImageUrl,
                      );
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1480),
                          child: DesktopTrackRow(
                            key: ValueKey(effectiveSong.id),
                            song: effectiveSong,
                            index: index,
                            queue: _songs,
                            playbackContext: playbackCtx,
                          ),
                        ),
                      );
                    },
                    childCount: _songs.length,
                  ),
                ),
              ] else
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final song = _songs[index];
                      final effectiveSong = (song.coverUrl.isEmpty || song.coverUrl.contains('default.jpg'))
                          ? song.copyWith(coverUrl: _currentImageUrl)
                          : song;
                      final playbackCtx = PlaybackContext(
                        id: widget.albumId.isNotEmpty ? widget.albumId : widget.albumTitle,
                        title: widget.albumTitle,
                        type: 'album',
                        coverUrl: _currentImageUrl,
                      );
                      return SongTile(
                        key: ValueKey(effectiveSong.id),
                        song: effectiveSong,
                        queue: _songs,
                        index: index,
                        playbackContext: playbackCtx,
                      );
                    },
                    childCount: _songs.length,
                  ),
                ),

              SliverToBoxAdapter(
                child: ValueListenableBuilder<Song?>(
                  valueListenable: activeSongNotifier,
                  builder: (context, song, _) => SizedBox(
                    height: AppDimensions.bottomClearance(
                      context,
                      hasActiveTrack: song != null,
                      hasBottomNav: false,
                    ),
                  ),
                ),
              ),
            ],
            ),
          ),

          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: MiniPlayer(),
          ),
        ],
      ),
    );
  }
}
