import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../logic/home_feed_provider.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/download_manager.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../../services/storage/history_manager.dart';
import '../../theme/app_theme.dart';
import '../../widgets/desktop/desktop_shell_scope.dart';
import '../../widgets/home/home_featured_albums.dart';
import '../../widgets/home/home_popular_artists.dart';
import '../../widgets/home/home_song_shelf.dart';

/// Dedicated BloomeeTunes-style Desktop Home view with time-aware greeting,
/// 4-column Quick Access Grid, and horizontal desktop shelves.
class DesktopHomeView extends StatefulWidget {
  const DesktopHomeView({super.key});

  @override
  State<DesktopHomeView> createState() => _DesktopHomeViewState();
}

class _DesktopHomeViewState extends State<DesktopHomeView> {
  final HomeFeedProvider _provider = HomeFeedProvider();

  @override
  void initState() {
    super.initState();
    _provider.loadFeed();
  }

  @override
  void dispose() {
    _provider.dispose();
    super.dispose();
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning';
    if (h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: ListenableBuilder(
        listenable: _provider,
        builder: (context, _) {
          final state = _provider.state;
          final recents = HistoryManager.historyNotifier.value;
          final trending = state.trendingMerged;
          const cardWidth = 160.0;
          const carouselHeight = 220.0;

          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 22, 24, 14),
                  child: Row(
                    children: [
                      Text(
                        _greeting(),
                        style: const TextStyle(
                          color: AppColors.textWhite,
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.4,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Refresh Feed',
                        icon: const Icon(Icons.refresh_rounded, color: AppColors.textSecondary, size: 20),
                        onPressed: () => _provider.loadFeed(forceRefresh: true),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(child: _buildQuickGrid(context, recents)),
              if (state.isLoading && trending.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: CircularProgressIndicator(color: AppColors.neonViolet, strokeWidth: 2.5),
                  ),
                )
              else ...[
                if (recents.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 18),
                      child: HomeSongShelf(
                        title: 'Recently Played',
                        icon: Icons.history_rounded,
                        songs: recents.take(15).toList(),
                        cardWidth: cardWidth,
                        carouselHeight: carouselHeight,
                      ),
                    ),
                  ),
                if (trending.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 18),
                      child: HomeSongShelf(
                        title: 'Trending Now',
                        icon: Icons.local_fire_department_rounded,
                        songs: trending,
                        cardWidth: cardWidth,
                        carouselHeight: carouselHeight,
                      ),
                    ),
                  ),
                if (state.featuredAlbums.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 18),
                      child: HomeFeaturedAlbums(
                        albums: state.featuredAlbums,
                        cardWidth: cardWidth,
                        carouselHeight: carouselHeight,
                      ),
                    ),
                  ),
                if (state.popularArtists.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 18),
                      child: HomePopularArtists(artists: state.popularArtists),
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 28)),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildQuickGrid(BuildContext context, List<Song> recents) {
    final nav = DesktopShellScope.maybeOf(context)?.navController;
    final items = [
      (
        'Liked Songs',
        '${FavoritesManager.favoritesNotifier.value.length} tracks',
        Icons.favorite_rounded,
        AppColors.neonViolet,
        () => nav?.selectTab('liked'),
      ),
      (
        'Downloads',
        '${DownloadManager.downloadedSongsNotifier.value.length} offline',
        Icons.download_done_rounded,
        AppColors.electricCyan,
        () => nav?.selectTab('downloads'),
      ),
      (
        'Your Library',
        'Playlists & Mixes',
        Icons.library_music_rounded,
        AppColors.primaryPurple,
        () => nav?.selectTab('library'),
      ),
      if (recents.isNotEmpty)
        (
          'Resume: ${recents.first.title}',
          recents.first.artist,
          Icons.play_arrow_rounded,
          AppColors.electricCyan,
          () => audioHandler.playSong(recents.first, queue: recents),
        ),
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 300,
          mainAxisExtent: 64,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
        ),
        itemCount: items.length,
        itemBuilder: (context, i) {
          final item = items[i];
          return RepaintBoundary(
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              mouseCursor: SystemMouseCursors.click,
              onTap: item.$5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: item.$4.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(item.$3, color: item.$4, size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.$1,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: AppColors.textWhite, fontSize: 13.5, fontWeight: FontWeight.w700),
                          ),
                          Text(
                            item.$2,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
