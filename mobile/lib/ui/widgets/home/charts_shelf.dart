import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../../domain/models/home_feed_models.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../theme/app_theme.dart';

/// Single unified Charts shelf replacing the duplicated Top 10, Chartbusters, and Popular Hits sections.
class ChartsShelf extends StatelessWidget {
  final List<RankedChartSong> top10Charts;
  final List<Song> trendingSongs;
  final String language;
  final double cardWidth;

  const ChartsShelf({
    super.key,
    required this.top10Charts,
    required this.trendingSongs,
    required this.language,
    required this.cardWidth,
  });

  @override
  Widget build(BuildContext context) {
    final songs = top10Charts.isNotEmpty
        ? top10Charts.map((c) => c.song).toList()
        : trendingSongs;
    if (songs.isEmpty) return const SizedBox.shrink();

    final padding = AppDimensions.screenPadding(context);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.35);
    final height = cardWidth + 14.0 + (36.0 * textScale);
    final displaySongs = songs.take(15).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(padding, 18, padding, 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Charts • $language',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: AppColors.textWhite,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                      ),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.neonViolet,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: const Size(48, 36),
                ),
                onPressed: () => audioHandler.playSong(displaySongs.first, queue: displaySongs),
                child: const Text(
                  'Play All',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: height,
          child: ListView.separated(
            padding: EdgeInsets.symmetric(horizontal: padding),
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: displaySongs.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final song = displaySongs[index];
              final cachePx = AppDimensions.memCachePhysical(context, cardWidth);
              return GestureDetector(
                key: ValueKey('chart_${song.id}_$index'),
                onTap: () => audioHandler.playSong(song, queue: displaySongs),
                child: SizedBox(
                  width: cardWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: Stack(
                          children: [
                            SizedBox(
                              width: cardWidth,
                              height: cardWidth,
                              child: song.coverUrl.isNotEmpty
                                  ? CachedNetworkImage(
                                      imageUrl: song.coverUrl,
                                      fit: BoxFit.cover,
                                      memCacheWidth: cachePx,
                                      memCacheHeight: cachePx,
                                      placeholder: (_, __) => Container(color: AppColors.surfaceElevated),
                                      errorWidget: (_, __, ___) => Container(
                                        color: AppColors.surfaceElevated,
                                        child: const Icon(Icons.leaderboard_rounded, color: AppColors.textMuted),
                                      ),
                                    )
                                  : Container(
                                      color: AppColors.surfaceElevated,
                                      child: const Icon(Icons.leaderboard_rounded, color: AppColors.textMuted),
                                    ),
                            ),
                            Positioned(
                              top: 8,
                              left: 8,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                decoration: BoxDecoration(
                                  color: AppColors.bgDark.withValues(alpha: 0.8),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: index == 0
                                        ? AppColors.neonViolet
                                        : AppColors.surfaceBorder,
                                  ),
                                ),
                                child: Text(
                                  '#${index + 1}',
                                  style: TextStyle(
                                    color: index == 0 ? AppColors.neonViolet : AppColors.textWhite,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: AppColors.textWhite,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: AppColors.textSecondary,
                              fontSize: 11,
                            ),
                      ),
                    ],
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
