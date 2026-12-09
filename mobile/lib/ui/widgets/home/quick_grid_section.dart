import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../domain/models/home_feed_models.dart';
import '../../../logic/home_feed_provider.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/playlist_manager.dart';
import '../../../services/storage/recent_containers_manager.dart';
import '../../screens/library/liked_songs_screen.dart';
import '../../screens/library/history_screen.dart';
import '../../screens/album_screen.dart';
import '../../screens/library/playlist_screen.dart';
import '../../screens/library/remote_playlist_screen.dart';
import '../../screens/daily_mix_detail_screen.dart';
import '../../theme/app_theme.dart';

/// Flagship Spotify-Style Dynamic 2x3 Quick Tiles Grid with instant 1-tap playback.
/// Dynamically grows from 1 to 6 items as albums/playlists are played,
/// hoists played containers to [0][0], and evicts the oldest [3][2] container.
class QuickGridSection extends StatelessWidget {
  final List<HomeQuickTile>? tiles;

  const QuickGridSection({
    super.key,
    this.tiles,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<HomeQuickTile>>(
      valueListenable: RecentContainersManager.containersNotifier,
      builder: (context, recentContainers, _) {
        final displayTiles = (tiles != null && tiles!.isNotEmpty)
            ? tiles!
            : recentContainers;

        // If user hasn't clicked/played any container yet, keep the home screen clean
        if (displayTiles.isEmpty) return const SizedBox.shrink();

        final activeTiles = displayTiles.take(6).toList();

        return LayoutBuilder(
          builder: (context, constraints) {
            final horizontalPad = AppDimensions.screenPadding(context);
            final availableWidth = constraints.maxWidth;
            final columns = availableWidth < 320 ? 1 : (availableWidth >= 600 ? 3 : 2);

            return Padding(
              padding: EdgeInsets.symmetric(horizontal: horizontalPad, vertical: 8),
              child: Column(
                children: [
                  for (int r = 0; r < (activeTiles.length / columns).ceil(); r++) ...[
                    if (r > 0) const SizedBox(height: 8),
                    Row(
                      children: [
                        for (int c = 0; c < columns; c++) ...[
                          if (c > 0) const SizedBox(width: 8),
                          Expanded(
                            child: (r * columns + c < activeTiles.length)
                                ? _QuickTileItem(tile: activeTiles[r * columns + c])
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _QuickTileItem extends StatelessWidget {
  final HomeQuickTile tile;

  const _QuickTileItem({required this.tile});

  IconData _getFallbackIcon() {
    switch (tile.type) {
      case 'liked':
        return Icons.favorite_rounded;
      case 'history':
        return Icons.history_rounded;
      case 'album':
        return Icons.album_rounded;
      case 'playlist':
        return Icons.queue_music_rounded;
      case 'hits':
        return Icons.local_fire_department_rounded;
      case 'decade':
        return Icons.radio_rounded;
      default:
        return Icons.queue_music_rounded;
    }
  }

  HomeQuickTile _resolveLiveTile() {
    if (tile.type == 'mix' && (tile.tracks.isEmpty || tile.coverUrl.isEmpty)) {
      final mixes = HomeFeedProvider.instance.state.dailyMixes;
      if (mixes.isNotEmpty) {
        final mixIndex = int.tryParse(tile.id.replaceAll(RegExp(r'[^0-9]'), ''));
        final matched = (mixIndex != null
                ? mixes.where((m) => m.index == mixIndex).firstOrNull
                : null) ??
            mixes.where((m) => m.title.toLowerCase() == tile.title.toLowerCase()).firstOrNull;
        if (matched != null && matched.tracks.isNotEmpty) {
          return HomeQuickTile(
            id: tile.id,
            title: matched.title,
            subtitle: matched.subtitle,
            coverUrl: matched.coverUrl.isNotEmpty ? matched.coverUrl : tile.coverUrl,
            gradient: tile.gradient,
            tracks: tile.tracks.isNotEmpty ? tile.tracks : matched.tracks,
            type: tile.type,
          );
        }
      }
    } else if (tile.type == 'playlist' && tile.tracks.isEmpty) {
      final plId = tile.id.startsWith('playlist_') ? tile.id.substring(9) : tile.id;
      final localPl = PlaylistManager.getPlaylist(plId);
      if (localPl != null && localPl.tracks.isNotEmpty) {
        return HomeQuickTile(
          id: tile.id,
          title: localPl.title,
          subtitle: '${localPl.tracks.length} songs',
          coverUrl: localPl.coverUrl.isNotEmpty ? localPl.coverUrl : tile.coverUrl,
          gradient: tile.gradient,
          tracks: localPl.tracks,
          type: tile.type,
        );
      }
    }
    return tile;
  }

  void _onTileTapped(BuildContext context) {
    HapticFeedback.lightImpact();
    final resolved = _resolveLiveTile();
    if (resolved.type == 'liked') {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const LikedSongsScreen()),
      );
    } else if (resolved.type == 'history') {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const HistoryScreen()),
      );
    } else if (resolved.type == 'album') {
      final albId = resolved.id.startsWith('album_') ? resolved.id.substring(6) : resolved.id;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AlbumScreen(
            albumId: albId,
            albumTitle: resolved.title,
            imageUrl: resolved.coverUrl,
          ),
        ),
      );
    } else if (resolved.type == 'playlist') {
      final plId = resolved.id.startsWith('playlist_') ? resolved.id.substring(9) : resolved.id;
      final localPlaylist = PlaylistManager.getPlaylist(plId);
      if (localPlaylist != null) {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => PlaylistScreen(
              playlistId: localPlaylist.id,
              playlistTitle: localPlaylist.title,
            ),
          ),
        );
      } else {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => RemotePlaylistScreen(
              playlistId: plId,
              playlistTitle: resolved.title,
              imageUrl: resolved.coverUrl,
            ),
          ),
        );
      }
    } else if (resolved.type == 'mix') {
      final mixIndex = int.tryParse(resolved.id.replaceAll(RegExp(r'[^0-9]'), '')) ?? 1;
      final mix = DailyMix(
        index: mixIndex,
        title: resolved.title,
        subtitle: resolved.subtitle ?? 'Your Daily Mix',
        coverUrl: resolved.coverUrl,
        accentColor: resolved.gradient.isNotEmpty ? resolved.gradient.last : const Color(0xFF10B981),
        tracks: resolved.tracks,
      );
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => DailyMixDetailScreen(mix: mix)),
      );
    } else if (resolved.tracks.isNotEmpty) {
      final playbackCtx = PlaybackContext(
        id: resolved.id,
        title: resolved.title,
        subtitle: resolved.subtitle,
        type: resolved.type,
        coverUrl: resolved.coverUrl,
      );
      audioHandler.playSong(resolved.tracks.first, queue: resolved.tracks, context: playbackCtx);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Opening ${resolved.title}...'),
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }

  void _onPlayTapped(BuildContext context) {
    HapticFeedback.mediumImpact();
    final resolved = _resolveLiveTile();
    if (resolved.tracks.isNotEmpty) {
      final playbackCtx = PlaybackContext(
        id: resolved.id,
        title: resolved.title,
        subtitle: resolved.subtitle,
        type: resolved.type,
        coverUrl: resolved.coverUrl,
      );
      audioHandler.playSong(resolved.tracks.first, queue: resolved.tracks, context: playbackCtx);
    } else {
      _onTileTapped(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final displayTile = _resolveLiveTile();
    final hasCover = displayTile.coverUrl.isNotEmpty;
    final isCompact = AppDimensions.isCompact(context);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final tileHeight = (56.0 * textScale.clamp(1.0, 1.25)).ceilToDouble();
    final thumbSize = isCompact ? 48.0 : 56.0;

    return InkWell(
      onTap: () => _onTileTapped(context),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: tileHeight,
        decoration: BoxDecoration(
          color: AppColors.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.surfaceBorder, width: 0.8),
        ),
        child: Row(
          children: [
            // Left square thumbnail
            ClipRRect(
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(8)),
              child: SizedBox(
                width: thumbSize,
                height: tileHeight,
                child: hasCover
                    ? CachedNetworkImage(
                        imageUrl: displayTile.coverUrl,
                        fit: BoxFit.cover,
                        memCacheWidth: AppDimensions.memCachePhysical(context, thumbSize),
                        memCacheHeight: AppDimensions.memCachePhysical(context, thumbSize),
                        placeholder: (_, __) => Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: tile.gradient,
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                          ),
                          child: Icon(_getFallbackIcon(), color: Colors.white70, size: isCompact ? 20 : 24),
                        ),
                        errorWidget: (_, __, ___) => Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: tile.gradient,
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                          ),
                          child: Icon(_getFallbackIcon(), color: Colors.white70, size: isCompact ? 20 : 24),
                        ),
                      )
                    : Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: tile.gradient,
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                        ),
                        child: Icon(_getFallbackIcon(), color: Colors.white, size: isCompact ? 20 : 24),
                      ),
              ),
            ),
            const SizedBox(width: 8),

            // Middle: Title & Subtitle
            Expanded(
              child: Text(
                displayTile.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textHeightBehavior: AppTheme.defaultTextHeightBehavior,
                style: GoogleFonts.outfit(
                  color: Colors.white,
                  fontSize: isCompact ? 11.5 : 12.5,
                  fontWeight: FontWeight.w700,
                  height: 1.15,
                  letterSpacing: -0.2,
                ),
              ),
            ),

            // Right: Instant 1-tap play button
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => _onPlayTapped(context),
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    width: isCompact ? 26 : 30,
                    height: isCompact ? 26 : 30,
                    decoration: BoxDecoration(
                      color: AppColors.neonViolet.withValues(alpha: 0.9),
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.neonViolet.withValues(alpha: 0.4),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: isCompact ? 16 : 20,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
