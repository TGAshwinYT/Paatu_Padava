import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/download_manager.dart';
import '../../theme/app_dimensions.dart';
import '../../widgets/mini_player.dart';
import '../../widgets/common/song_tile.dart';
import '../../widgets/desktop/desktop_shell_scope.dart';
import '../../widgets/desktop/desktop_track_table.dart';

class LikedSongsScreen extends StatefulWidget {
  const LikedSongsScreen({Key? key}) : super(key: key);

  @override
  State<LikedSongsScreen> createState() => _LikedSongsScreenState();
}

class _LikedSongsScreenState extends State<LikedSongsScreen> {
  final TextEditingController _filterController = TextEditingController();
  String _filterQuery = '';

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0D0B14),
      body: Stack(
        children: [
          ValueListenableBuilder<List<Song>>(
            valueListenable: FavoritesManager.favoritesNotifier,
            builder: (context, favorites, _) {
              final filtered = _filterQuery.isEmpty
                  ? favorites
                  : favorites.where((s) =>
                      s.title.toLowerCase().contains(_filterQuery.toLowerCase()) ||
                      s.artist.toLowerCase().contains(_filterQuery.toLowerCase())).toList();

              return CustomScrollView(
                slivers: [
                  // Spotify-Style Gradient Header
                  SliverAppBar(
                    expandedHeight: 280,
                    pinned: true,
                    backgroundColor: const Color(0xFF1E1B4B),
                    leading: IconButton(
                      icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                      onPressed: () => Navigator.pop(context),
                    ),
                    flexibleSpace: FlexibleSpaceBar(
                      background: Container(
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              Color(0xFF4338CA),
                              Color(0xFF312E81),
                              Color(0xFF0D0B14),
                            ],
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                          ),
                        ),
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            MediaQuery.sizeOf(context).width < 340 ? 16 : 20,
                            MediaQuery.sizeOf(context).width < 340 ? 50 : 70,
                            MediaQuery.sizeOf(context).width < 340 ? 16 : 20,
                            16,
                          ),
                          child: Align(
                            alignment: Alignment.bottomLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.bottomLeft,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Container(
                                    width: MediaQuery.sizeOf(context).width < 340 ? 64 : 80,
                                    height: MediaQuery.sizeOf(context).width < 340 ? 64 : 80,
                                    decoration: BoxDecoration(
                                      gradient: const LinearGradient(
                                        colors: [Color(0xFF4F46E5), Color(0xFFEC4899)],
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                      ),
                                      borderRadius: BorderRadius.circular(16),
                                      boxShadow: [
                                        BoxShadow(
                                          color: const Color(0xFFEC4899).withValues(alpha: 0.35),
                                          blurRadius: 20,
                                          offset: const Offset(0, 8),
                                        ),
                                      ],
                                    ),
                                    child: Icon(
                                      Icons.favorite_rounded,
                                      color: Colors.white,
                                      size: MediaQuery.sizeOf(context).width < 340 ? 36 : 44,
                                    ),
                                  ),
                                  const SizedBox(width: 16),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Text(
                                        'PLAYLIST',
                                        style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.2),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Liked Songs',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: MediaQuery.sizeOf(context).width < 340 ? 22 : 26,
                                          fontWeight: FontWeight.w900,
                                          letterSpacing: -0.5,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        '${favorites.length} songs',
                                        style: const TextStyle(color: Colors.white60, fontSize: 13),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // Actions & Filter Bar
                  if (favorites.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            // Big Spotify Green Play Button
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF1DB954),
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                                elevation: 6,
                              ),
                              icon: const Icon(Icons.play_arrow_rounded, color: Colors.black, size: 26),
                              label: const Text('Play All', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                              onPressed: () {
                                const playbackCtx = PlaybackContext(
                                  id: 'liked_songs',
                                  title: 'Liked Songs',
                                  type: 'liked',
                                );
                                audioHandler.playSong(favorites.first, queue: favorites, context: playbackCtx);
                              },
                            ),
                            Row(
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.shuffle_rounded, color: Colors.white70, size: 24),
                                  tooltip: 'Shuffle Play',
                                  onPressed: () {
                                    const playbackCtx = PlaybackContext(
                                      id: 'liked_songs',
                                      title: 'Liked Songs',
                                      type: 'liked',
                                    );
                                    final shuffled = List<Song>.from(favorites)..shuffle();
                                    audioHandler.playSong(shuffled.first, queue: shuffled, context: playbackCtx);
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(Icons.queue_music_rounded, color: Colors.white70, size: 24),
                                  tooltip: 'Add All to Queue',
                                  onPressed: () {
                                    audioHandler.addAllToQueue(favorites);
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('Added ${favorites.length} liked songs to queue'),
                                        backgroundColor: const Color(0xFFA855F7),
                                      ),
                                    );
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(Icons.download_for_offline_outlined, color: Colors.white70, size: 24),
                                  tooltip: 'Download All',
                                  onPressed: () {
                                    for (final s in favorites) {
                                      DownloadManager.downloadSong(s);
                                    }
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('Downloading ${favorites.length} liked songs...'), backgroundColor: const Color(0xFF10B981)),
                                    );
                                  },
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Filter search input
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                        child: Container(
                          height: 42,
                          decoration: BoxDecoration(
                            color: const Color(0xFF1A152B),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
                          ),
                          child: TextField(
                            controller: _filterController,
                            onChanged: (val) => setState(() => _filterQuery = val.trim()),
                            style: const TextStyle(color: Colors.white, fontSize: 13),
                            decoration: InputDecoration(
                              hintText: 'Search in liked songs...',
                              hintStyle: const TextStyle(color: Colors.white30, fontSize: 13),
                              prefixIcon: const Icon(Icons.search_rounded, color: Colors.white38, size: 18),
                              suffixIcon: _filterQuery.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.clear, color: Colors.white38, size: 16),
                                      onPressed: () {
                                        _filterController.clear();
                                        setState(() => _filterQuery = '');
                                      },
                                    )
                                  : null,
                              border: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],

                  // Empty State
                  if (favorites.isEmpty)
                    SliverToBoxAdapter(
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 32),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(24),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF1A152B),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                                ),
                                child: const Icon(Icons.favorite_outline_rounded, size: 52, color: Color(0xFFEC4899)),
                              ),
                              const SizedBox(height: 20),
                              const Text(
                                'No liked songs yet',
                                style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                'Tap the heart icon on any track to save it here for instant access anytime.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.white54, fontSize: 14),
                              ),
                              const SizedBox(height: 24),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFFA855F7),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                                ),
                                onPressed: () => Navigator.pop(context),
                                child: const Text('Explore Music', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    // Songs List
                    if (DesktopShellScope.maybeOf(context) != null) ...[
                      SliverToBoxAdapter(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1480),
                            child: const DesktopTrackTableHeader(),
                          ),
                        ),
                      ),
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          12, 4, 12,
                          AppDimensions.bottomClearance(context, hasBottomNav: false),
                        ),
                        sliver: SliverFixedExtentList(
                          itemExtent: 56,
                          delegate: SliverChildBuilderDelegate(
                            (context, index) => Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 1480),
                                child: DesktopTrackRow(
                                  song: filtered[index],
                                  index: index,
                                  queue: filtered,
                                  playbackContext: const PlaybackContext(
                                    id: 'liked_songs',
                                    title: 'Liked Songs',
                                    type: 'liked',
                                  ),
                                ),
                              ),
                            ),
                            childCount: filtered.length,
                          ),
                        ),
                      ),
                    ] else
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        12,
                        10,
                        12,
                        AppDimensions.bottomClearance(context, hasBottomNav: false),
                      ),
                      sliver: SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final song = filtered[index];
                            return SongTile(
                              song: song,
                              queue: filtered,
                              index: index,
                              playbackContext: const PlaybackContext(
                                id: 'liked_songs',
                                title: 'Liked Songs',
                                type: 'liked',
                              ),
                            );
                          },
                          childCount: filtered.length,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),

          // Docked Mini Player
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
