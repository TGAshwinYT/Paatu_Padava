import 'package:flutter/material.dart';
import '../../logic/home_feed_provider.dart';
import '../../domain/models/song.dart';
import '../../services/auth/auth_manager.dart';
import '../../services/storage/history_manager.dart';
import '../../services/audio/player_handler.dart';
import '../../services/storage/recent_containers_manager.dart';
import '../../services/storage/settings_manager.dart';
import '../theme/app_theme.dart';
import '../widgets/account_bar_button.dart';
import '../widgets/home/charts_shelf.dart';
import '../widgets/home/daily_mixes_shelf.dart';
import '../widgets/home/guest_mode_banner.dart';
import '../widgets/home/home_category_pills.dart';
import '../widgets/home/home_error_view.dart';
import '../widgets/home/home_featured_albums.dart';
import '../widgets/home/home_popular_artists.dart';
import '../widgets/home/home_song_shelf.dart';
import '../widgets/home/popular_radio_shelf.dart';
import '../widgets/home/portrait_discovery_shelf.dart';
import '../widgets/home/quick_grid_section.dart';
import '../widgets/home/recents_shelf.dart';
import '../widgets/home/start_listening_carousel.dart';
import '../widgets/sync_status_indicator.dart';
import 'library/history_screen.dart';
import 'settings/settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  void initState() {
    super.initState();
    HomeFeedProvider.instance.init();
    RecentContainersManager.init();
  }

  String _getGreeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgDark,
      body: SafeArea(
        child: RefreshIndicator(
          color: AppColors.neonViolet,
          backgroundColor: AppColors.surfaceElevated,
          onRefresh: () => HomeFeedProvider.instance.loadFeed(forceRefresh: true),
          child: AnimatedBuilder(
            animation: HomeFeedProvider.instance,
            builder: (context, _) {
              final feedProvider = HomeFeedProvider.instance;
              final feedState = feedProvider.state;
              final currentLang = feedProvider.currentLanguage;
              final filter = feedState.homeFilter;
              final cardWidth = AppDimensions.homeCardWidth(context);
              final carouselHeight = AppDimensions.homeCarouselHeight(context, cardWidth);
              final padding = AppDimensions.screenPadding(context);

              final showAll = filter == 'all';
              final showMusic = showAll || filter == 'music';
              final showPlaylists = showAll || filter == 'playlists';
              final showForYou = showAll || filter == 'for_you';

              final startSongs = feedState.quickPicks.isNotEmpty
                  ? feedState.quickPicks
                  : feedState.madeForYou;

              return CustomScrollView(
                physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                slivers: [
                  SliverToBoxAdapter(
                    child: _HomeTopBar(
                      padding: padding,
                      greeting: _getGreeting(),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: ValueListenableBuilder<AuthUser?>(
                      valueListenable: AuthManager.authNotifier,
                      builder: (context, user, _) {
                        if (user == null || user.isGuest) {
                          return const GuestModeBanner();
                        }
                        return const SizedBox.shrink();
                      },
                    ),
                  ),
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.only(top: 6, bottom: 8),
                      child: HomeCategoryPills(),
                    ),
                  ),
                  if (feedState.isLoading && feedState.isEmpty)
                    const SliverToBoxAdapter(
                      child: SizedBox(
                        height: 320,
                        child: Center(
                          child: CircularProgressIndicator(color: AppColors.neonViolet),
                        ),
                      ),
                    )
                  else if (feedState.appError != null && feedState.isEmpty)
                    SliverToBoxAdapter(
                      child: HomeErrorView(
                        error: feedState.appError!,
                        onRetry: () => feedProvider.loadFeed(forceRefresh: true),
                      ),
                    )
                  else ...[
                    if (showForYou || showPlaylists)
                      const SliverToBoxAdapter(
                        child: RepaintBoundary(child: QuickGridSection()),
                      ),
                    if (showForYou || showPlaylists)
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: ValueListenableBuilder<List<Song>>(
                            valueListenable: HistoryManager.historyNotifier,
                            builder: (context, recentSongs, _) {
                              final history = recentSongs.isNotEmpty
                                  ? recentSongs
                                  : feedState.recentHistory;
                              return RecentsShelf(
                                recentSongs: history,
                                cardWidth: cardWidth,
                              );
                            },
                          ),
                        ),
                      ),
                    if ((showForYou || showMusic) &&
                        SettingsManager.isHomeShowQuickPicksEnabled &&
                        startSongs.isNotEmpty)
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: StartListeningCarousel(
                            songs: startSongs,
                            subtitle: feedProvider.timeOfDaySubtitle,
                          ),
                        ),
                      ),
                    if (showForYou && feedState.madeForYou.isNotEmpty)
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: HomeSongShelf(
                            title: 'Recommended For You',
                            badgeText: 'MADE FOR YOU',
                            badgeColor: AppColors.neonViolet,
                            subtitle: 'Tuned to your favorite artists & recent plays',
                            icon: Icons.auto_awesome_rounded,
                            iconColor: AppColors.neonViolet,
                            songs: feedState.madeForYou,
                            cardWidth: cardWidth,
                            carouselHeight: carouselHeight,
                            onSeeAll: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(builder: (_) => const HistoryScreen()),
                              );
                            },
                            onPlayAll: () => audioHandler.playSong(
                              feedState.madeForYou.first,
                              queue: feedState.madeForYou,
                            ),
                          ),
                        ),
                      ),
                    if ((showForYou || showPlaylists) && feedState.dailyMixes.isNotEmpty)
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: DailyMixesShelf(mixes: feedState.dailyMixes),
                        ),
                      ),
                    if ((showAll || showPlaylists) && feedState.popularArtists.isNotEmpty)
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: PopularRadioShelf(
                            artists: feedState.popularArtists,
                            cardWidth: cardWidth,
                          ),
                        ),
                      ),
                    if (showMusic &&
                        (feedState.top10Charts.isNotEmpty || feedState.trendingMerged.isNotEmpty))
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: ChartsShelf(
                            top10Charts: feedState.top10Charts,
                            trendingSongs: feedState.trendingMerged,
                            language: currentLang,
                            cardWidth: cardWidth,
                          ),
                        ),
                      ),
                    if ((showMusic || showPlaylists) && feedState.featuredAlbums.isNotEmpty)
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: HomeFeaturedAlbums(
                            albums: feedState.featuredAlbums,
                            cardWidth: cardWidth,
                            carouselHeight: carouselHeight,
                          ),
                        ),
                      ),
                    if (showMusic && feedState.popularArtists.isNotEmpty)
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: HomePopularArtists(artists: feedState.popularArtists),
                        ),
                      ),
                    if (showMusic && feedState.newReleases.isNotEmpty)
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: HomeSongShelf(
                            title: 'New $currentLang Releases',
                            badgeText: 'FRESH DROPS',
                            badgeColor: AppColors.electricCyan,
                            subtitle: 'Latest singles & albums',
                            icon: Icons.new_releases_rounded,
                            iconColor: AppColors.electricCyan,
                            songs: feedState.newReleases,
                            cardWidth: cardWidth,
                            carouselHeight: carouselHeight,
                            onPlayAll: () => audioHandler.playSong(
                              feedState.newReleases.first,
                              queue: feedState.newReleases,
                            ),
                          ),
                        ),
                      ),
                    if ((showForYou || showMusic) &&
                        (feedState.madeForYou.isNotEmpty || feedState.trendingMerged.isNotEmpty))
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: PortraitDiscoveryShelf(
                            title: 'Find your next favourite song',
                            seedSongs: feedState.madeForYou.isNotEmpty
                                ? feedState.madeForYou
                                : feedState.trendingMerged,
                            recentHistory: feedState.recentHistory,
                            trendingMerged: feedState.trendingMerged,
                            newReleases: feedState.newReleases,
                          ),
                        ),
                      ),
                  ],
                  SliverToBoxAdapter(
                    child: ValueListenableBuilder<Song?>(
                      valueListenable: activeSongNotifier,
                      builder: (context, song, _) => SizedBox(
                        height: AppDimensions.bottomClearance(
                          context,
                          hasActiveTrack: song != null,
                          hasBottomNav: true,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _HomeTopBar extends StatelessWidget {
  final double padding;
  final String greeting;

  const _HomeTopBar({
    required this.padding,
    required this.greeting,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(padding, 14, padding, 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(11),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.neonViolet.withValues(alpha: 0.35),
                        blurRadius: 12,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(11),
                    child: Image.asset('assets/logo.png', fit: BoxFit.cover),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ValueListenableBuilder<AuthUser?>(
                    valueListenable: AuthManager.authNotifier,
                    builder: (context, user, _) {
                      final name = (user != null && !user.isGuest && user.username.isNotEmpty)
                          ? user.username
                          : 'Music Lover';
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Paatu Padava',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                  color: AppColors.textWhite,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.4,
                                ),
                          ),
                          Text(
                            '$greeting, $name',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                  color: AppColors.electricCyan,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SyncStatusIndicator(),
              IconButton(
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                padding: const EdgeInsets.all(6),
                icon: const Icon(Icons.settings_outlined, color: AppColors.textWhite, size: 22),
                tooltip: 'Settings',
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  );
                },
              ),
              const AccountBarButton(),
            ],
          ),
        ],
      ),
    );
  }
}
