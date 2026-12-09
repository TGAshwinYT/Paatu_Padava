import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../desktop/desktop_carousel_wrapper.dart';
import '../../../logic/home/discovery_seed_selector.dart';
import '../../../domain/models/song.dart';
import '../../../services/auth/auth_manager.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../../services/storage/history_manager.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/audio/radio_engine.dart';
import '../../../services/storage/settings_manager.dart';
import '../../theme/app_theme.dart';

/// Tall portrait discovery cards ("Find your next favourite song") in Paatu Padava's theme.
class PortraitDiscoveryShelf extends StatefulWidget {
  final String title;
  final List<Song> seedSongs;
  final List<Song> recentHistory;
  final List<Song> trendingMerged;
  final List<Song> newReleases;

  const PortraitDiscoveryShelf({
    super.key,
    required this.title,
    required this.seedSongs,
    this.recentHistory = const [],
    this.trendingMerged = const [],
    this.newReleases = const [],
  });

  @override
  State<PortraitDiscoveryShelf> createState() => _PortraitDiscoveryShelfState();
}

class _PortraitDiscoveryShelfState extends State<PortraitDiscoveryShelf> {
  String? _loadingSongId;

  Future<void> _onCardTap(DiscoverySeedItem item, List<DiscoverySeedItem> allItems) async {
    if (_loadingSongId != null) return;
    setState(() => _loadingSongId = item.song.id);
    try {
      final radio = await RadioEngine.buildSongRadio(item.song);
      final queue = radio.isNotEmpty ? radio : allItems.map((e) => e.song).toList();
      await audioHandler.playSong(item.song, queue: queue);
    } finally {
      if (mounted) {
        setState(() => _loadingSongId = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final seeds = DiscoverySeedSelector.selectSeeds(
      favorites: FavoritesManager.favoritesNotifier.value,
      recentHistory: widget.recentHistory.isNotEmpty
          ? widget.recentHistory
          : HistoryManager.historyNotifier.value,
      madeForYou: widget.seedSongs,
      trendingMerged: widget.trendingMerged,
      newReleases: widget.newReleases,
      favoriteArtists: AuthManager.currentUser?.favoriteArtists ?? const [],
      preferredLanguages: SettingsManager.preferredLanguages,
      limit: 8,
    );

    if (seeds.isEmpty) return const SizedBox.shrink();

    final padding = AppDimensions.screenPadding(context);
    final cardWidth = AppDimensions.isCompact(context) ? 140.0 : 156.0;
    final cardHeight = (cardWidth * 1.42).roundToDouble();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(padding, 20, padding, 10),
          child: Text(
            widget.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: AppColors.textWhite,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                ),
          ),
        ),
        SizedBox(
          height: cardHeight,
          child: DesktopCarouselWrapper(
            builder: (scrollController) => ListView.separated(
              controller: scrollController,
              padding: EdgeInsets.symmetric(horizontal: padding),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: seeds.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final item = seeds[index];
              final song = item.song;
              final isLoading = _loadingSongId == song.id;
              final cacheW = AppDimensions.memCachePhysical(context, cardWidth);
              final cacheH = AppDimensions.memCachePhysical(context, cardHeight);

              return GestureDetector(
                key: ValueKey('portrait_${song.id}_$index'),
                onTap: () => _onCardTap(item, seeds),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: SizedBox(
                    width: cardWidth,
                    height: cardHeight,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (song.coverUrl.isNotEmpty)
                          CachedNetworkImage(
                            imageUrl: song.coverUrl,
                            fit: BoxFit.cover,
                            memCacheWidth: cacheW,
                            memCacheHeight: cacheH,
                            placeholder: (_, __) => Container(color: AppColors.surfaceElevated),
                            errorWidget: (_, __, ___) => Container(
                              decoration: const BoxDecoration(gradient: AppColors.purpleGradient),
                            ),
                          )
                        else
                          Container(decoration: const BoxDecoration(gradient: AppColors.purpleGradient)),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                AppColors.bgDark.withValues(alpha: 0.25),
                                Colors.transparent,
                                AppColors.bgDark.withValues(alpha: 0.94),
                              ],
                              stops: const [0.0, 0.35, 1.0],
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Flexible(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: AppColors.bgDark.withValues(alpha: 0.72),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: AppColors.primaryPurple.withValues(alpha: 0.45),
                                        ),
                                      ),
                                      child: Text(
                                        item.reasonLabel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                              color: AppColors.textWhite,
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Container(
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      color: AppColors.bgDark.withValues(alpha: 0.72),
                                      shape: BoxShape.circle,
                                    ),
                                    child: isLoading
                                        ? const Padding(
                                            padding: EdgeInsets.all(5),
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: AppColors.textWhite,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.play_arrow_rounded,
                                            size: 16,
                                            color: AppColors.textWhite,
                                          ),
                                  ),
                                ],
                              ),
                              Flexible(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Similar to ${item.cleanTitle}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                            color: AppColors.textWhite,
                                            fontWeight: FontWeight.w700,
                                            height: 1.15,
                                          ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      item.subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                            color: AppColors.textSecondary,
                                            fontWeight: FontWeight.w500,
                                          ),
                                    ),
                                  ],
                                ),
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
          ),
        ),
      ],
    );
  }
}
