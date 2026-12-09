import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../../models/song.dart';
import '../../../services/player_handler.dart';
import '../../../services/radio_engine.dart';
import '../../theme/app_theme.dart';

/// Tall portrait discovery cards ("Find your next favourite song") in Paatu Padava's theme.
class PortraitDiscoveryShelf extends StatelessWidget {
  final String title;
  final List<Song> seedSongs;

  const PortraitDiscoveryShelf({
    super.key,
    required this.title,
    required this.seedSongs,
  });

  @override
  Widget build(BuildContext context) {
    if (seedSongs.isEmpty) return const SizedBox.shrink();

    final padding = AppDimensions.screenPadding(context);
    final cardWidth = AppDimensions.isCompact(context) ? 136.0 : 152.0;
    final cardHeight = (cardWidth * 1.36).roundToDouble();
    final seeds = seedSongs.take(6).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(padding, 20, padding, 10),
          child: Text(
            title,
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
        SizedBox(
          height: cardHeight,
          child: ListView.separated(
            padding: EdgeInsets.symmetric(horizontal: padding),
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: seeds.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final song = seeds[index];
              final cacheW = AppDimensions.memCachePhysical(context, cardWidth);
              final cacheH = AppDimensions.memCachePhysical(context, cardHeight);

              return GestureDetector(
                key: ValueKey('portrait_${song.id}_$index'),
                onTap: () async {
                  final radio = await RadioEngine.buildSongRadio(song);
                  final queue = radio.isNotEmpty ? radio : seeds;
                  await audioHandler.playSong(song, queue: queue);
                },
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
                                Colors.transparent,
                                AppColors.bgDark.withValues(alpha: 0.9),
                              ],
                              stops: const [0.35, 1.0],
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Similar to ${song.title}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                      color: AppColors.textWhite,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      height: 1.2,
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
      ],
    );
  }
}
