import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../screens/artist_screen.dart';
import '../../theme/app_theme.dart';

/// Horizontal "Popular radio" shelf built from top regional artists in Paatu Padava's theme.
class PopularRadioShelf extends StatelessWidget {
  final List<Map<String, dynamic>> artists;
  final double cardWidth;

  const PopularRadioShelf({
    super.key,
    required this.artists,
    required this.cardWidth,
  });

  @override
  Widget build(BuildContext context) {
    if (artists.isEmpty) return const SizedBox.shrink();

    final padding = AppDimensions.screenPadding(context);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.35);
    final height = cardWidth + 12.0 + (36.0 * textScale);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(padding, 18, padding, 10),
          child: Text(
            'Popular radio',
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
          height: height,
          child: ListView.separated(
            padding: EdgeInsets.symmetric(horizontal: padding),
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: artists.length > 10 ? 10 : artists.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final art = artists[index];
              final id = art['id']?.toString() ?? '';
              final name = Song.sanitize(art['name']?.toString() ?? 'Artist');
              final image = art['image']?.toString() ?? '';
              final cachePx = AppDimensions.memCachePhysical(context, cardWidth);

              return GestureDetector(
                key: ValueKey('radio_${id.isNotEmpty ? id : name}_$index'),
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ArtistScreen(
                        artistId: id,
                        artistName: name,
                        imageUrl: image,
                      ),
                    ),
                  );
                },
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
                              child: image.isNotEmpty
                                  ? CachedNetworkImage(
                                      imageUrl: image,
                                      fit: BoxFit.cover,
                                      memCacheWidth: cachePx,
                                      memCacheHeight: cachePx,
                                      placeholder: (_, __) => Container(color: AppColors.surfaceElevated),
                                      errorWidget: (_, __, ___) => Container(
                                        color: AppColors.surfaceElevated,
                                        child: const Icon(Icons.radio_rounded, color: AppColors.textMuted),
                                      ),
                                    )
                                  : Container(
                                      decoration: const BoxDecoration(gradient: AppColors.purpleGradient),
                                      child: const Icon(Icons.radio_rounded, color: AppColors.textWhite, size: 34),
                                    ),
                            ),
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      Colors.transparent,
                                      AppColors.bgDark.withValues(alpha: 0.78),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            Positioned(
                              top: 8,
                              right: 8,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: AppColors.bgDark.withValues(alpha: 0.75),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: AppColors.electricCyan.withValues(alpha: 0.5)),
                                ),
                                child: const Text(
                                  'RADIO',
                                  style: TextStyle(
                                    color: AppColors.electricCyan,
                                    fontSize: 9,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.6,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '$name Radio',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: AppColors.textWhite,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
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
