import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../theme/app_theme.dart';
import '../cover_art_image.dart';

/// Spotify Desktop-style Search header: Top Result hero card (left 40%)
/// alongside the top 4 matching tracks (right 60%).
class DesktopSearchTopSection extends StatelessWidget {
  final Song topSong;
  final List<Song> topTracks;
  final Widget Function(Song song) songTileBuilder;
  final VoidCallback onPlayTop;

  const DesktopSearchTopSection({
    super.key,
    required this.topSong,
    required this.topTracks,
    required this.songTileBuilder,
    required this.onPlayTop,
  });

  @override
  Widget build(BuildContext context) {
    final visibleTracks = topTracks.take(4).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: Text(
                    'Top result',
                    style: TextStyle(
                      color: AppColors.textWhite,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                _TopResultHeroCard(song: topSong, onPlay: onPlayTop),
              ],
            ),
          ),
          const SizedBox(width: 24),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(bottom: 6),
                  child: Text(
                    'Songs',
                    style: TextStyle(
                      color: AppColors.textWhite,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                for (final song in visibleTracks) songTileBuilder(song),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TopResultHeroCard extends StatefulWidget {
  final Song song;
  final VoidCallback onPlay;

  const _TopResultHeroCard({
    required this.song,
    required this.onPlay,
  });

  @override
  State<_TopResultHeroCard> createState() => _TopResultHeroCardState();
}

class _TopResultHeroCardState extends State<_TopResultHeroCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final song = widget.song;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPlay,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: _hovered
                ? AppColors.surfaceElevated.withValues(alpha: 0.95)
                : AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _hovered
                  ? AppColors.surfaceBorderHighlight
                  : AppColors.surfaceBorder,
            ),
          ),
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      width: 96,
                      height: 96,
                      child: CoverArtImage(
                        song: song,
                        coverUrl: song.coverUrl,
                        width: 96,
                        height: 96,
                        borderRadius: BorderRadius.circular(10),
                        memCacheWidth: 256,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    song.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.textWhite,
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          song.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text(
                          'Song',
                          style: TextStyle(
                            color: AppColors.textWhite,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              Positioned(
                right: 0,
                bottom: 0,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 160),
                  opacity: _hovered ? 1.0 : 0.85,
                  child: Material(
                    color: AppColors.neonViolet,
                    shape: const CircleBorder(),
                    elevation: _hovered ? 8 : 3,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: widget.onPlay,
                      child: const SizedBox(
                        width: 48,
                        height: 48,
                        child: Icon(
                          Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 28,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
