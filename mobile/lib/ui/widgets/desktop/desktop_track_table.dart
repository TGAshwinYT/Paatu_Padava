import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/download_manager.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../theme/app_theme.dart';
import '../add_to_playlist_dialog.dart';
import '../cover_art_image.dart';
import 'desktop_track_table_header.dart';
export 'desktop_track_table_header.dart';

/// Spotify/Apple Music-grade virtualized track table for Desktop views.
/// Provides column headers, fixed 56px rows (`SliverFixedExtentList`),
/// hover actions, single-click selection, double-click playback, and
/// right-click context menus.
class DesktopTrackTable extends StatefulWidget {
  final List<Song> songs;
  final PlaybackContext? playbackContext;
  final void Function(Song song, int index)? onRemove;
  final String removeTooltip;
  final double bottomPadding;

  const DesktopTrackTable({
    super.key,
    required this.songs,
    this.playbackContext,
    this.onRemove,
    this.removeTooltip = 'Remove',
    this.bottomPadding = 24,
  });

  /// Returns true when the current subtree is hosted inside [DesktopShell].
  static bool isDesktop(BuildContext context) {
    return MediaQuery.sizeOf(context).width >= 600 &&
        context.findAncestorWidgetOfExactType<DesktopTrackTable>() != null;
  }

  @override
  State<DesktopTrackTable> createState() => _DesktopTrackTableState();
}

class _DesktopTrackTableState extends State<DesktopTrackTable> {
  int? _selectedIndex;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1480),
              child: DesktopTrackTableHeader(
                onHasRemove: widget.onRemove != null,
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.only(bottom: widget.bottomPadding),
          sliver: SliverFixedExtentList(
            itemExtent: 56,
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final song = widget.songs[index];
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1480),
                    child: DesktopTrackRow(
                      song: song,
                      index: index,
                      queue: widget.songs,
                      playbackContext: widget.playbackContext,
                      selected: _selectedIndex == index,
                      onSelect: () => setState(() => _selectedIndex = index),
                      onRemove: widget.onRemove != null
                          ? () => widget.onRemove!(song, index)
                          : null,
                      removeTooltip: widget.removeTooltip,
                    ),
                  ),
                );
              },
              childCount: widget.songs.length,
            ),
          ),
        ),
      ],
    );
  }
}

/// Interactive single row inside a desktop track table with hover, selection,
/// double-click playback, and right-click context menu.
class DesktopTrackRow extends StatefulWidget {
  final Song song;
  final int index;
  final List<Song> queue;
  final PlaybackContext? playbackContext;
  final bool selected;
  final VoidCallback? onSelect;
  final VoidCallback? onRemove;
  final String removeTooltip;
  final EdgeInsetsGeometry padding;

  const DesktopTrackRow({
    super.key,
    required this.song,
    required this.index,
    required this.queue,
    this.playbackContext,
    this.selected = false,
    this.onSelect,
    this.onRemove,
    this.removeTooltip = 'Remove',
    this.padding = const EdgeInsets.symmetric(horizontal: 20),
  });

  @override
  State<DesktopTrackRow> createState() => _DesktopTrackRowState();
}

class _DesktopTrackRowState extends State<DesktopTrackRow> {
  bool _hovered = false;

  String _formatDuration(int seconds) {
    if (seconds <= 0) return '--:--';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  String _sourceLabel() {
    if (DownloadManager.isDownloaded(widget.song.id)) return 'OFF';
    switch (widget.song.source.toLowerCase()) {
      case 'saavn':
        return 'HQ';
      case 'youtube':
        return 'YT';
      case 'audius':
        return 'AUD';
      default:
        return 'WEB';
    }
  }

  void _playTrack() {
    audioHandler.playSong(
      widget.song,
      queue: widget.queue,
      context: widget.playbackContext,
    );
  }

  Future<void> _showContextMenu(Offset globalPosition) async {
    final isFav = FavoritesManager.isFavorite(widget.song.id);
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;

    final choice = await showMenu<String>(
      context: context,
      color: const Color(0xFF1E293B),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        const PopupMenuItem(value: 'play', child: Text('Play now', style: TextStyle(color: Colors.white))),
        const PopupMenuItem(value: 'next', child: Text('Play next', style: TextStyle(color: Colors.white))),
        const PopupMenuItem(value: 'queue', child: Text('Add to queue', style: TextStyle(color: Colors.white))),
        const PopupMenuItem(value: 'playlist', child: Text('Add to playlist', style: TextStyle(color: Colors.white))),
        PopupMenuItem(
          value: 'like',
          child: Text(isFav ? 'Remove from Liked' : 'Save to Liked', style: const TextStyle(color: Colors.white)),
        ),
        if (widget.onRemove != null)
          PopupMenuItem(
            value: 'remove',
            child: Text(widget.removeTooltip, style: const TextStyle(color: Colors.redAccent)),
          ),
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'play':
        _playTrack();
        break;
      case 'next':
        audioHandler.queueHandler.insertNext(widget.song);
        break;
      case 'queue':
        audioHandler.addToQueue(widget.song);
        break;
      case 'playlist':
        AddToPlaylistDialog.show(context, widget.song);
        break;
      case 'like':
        FavoritesManager.toggleFavorite(widget.song);
        break;
      case 'remove':
        widget.onRemove?.call();
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeId = isAudioHandlerInitialized ? audioHandler.currentSong?.id : null;
    final isCurrent = activeId != null && activeId == widget.song.id;
    final bgColor = widget.selected
        ? AppColors.neonViolet.withValues(alpha: 0.16)
        : (_hovered ? Colors.white.withValues(alpha: 0.06) : Colors.transparent);

    return LayoutBuilder(
      builder: (context, constraints) {
        final showAlbum = constraints.maxWidth >= 680;
        final showSource = constraints.maxWidth >= 860;
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onSelect,
            onDoubleTap: _playTrack,
            onSecondaryTapDown: (d) => _showContextMenu(d.globalPosition),
            child: Container(
              height: 56,
              padding: widget.padding,
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 38,
                    child: Center(
                      child: _hovered
                          ? IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                              icon: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 20),
                              onPressed: _playTrack,
                            )
                          : Text(
                              '${widget.index + 1}',
                              style: TextStyle(
                                color: isCurrent ? AppColors.electricCyan : const Color(0xFF94A3B8),
                                fontSize: 13,
                                fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w400,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 5,
                    child: Row(
                      children: [
                        CoverArtImage(
                          song: widget.song,
                          width: 40,
                          height: 40,
                          borderRadius: BorderRadius.circular(6),
                          memCacheWidth: 96,
                          memCacheHeight: 96,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.song.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: isCurrent ? AppColors.electricCyan : Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                widget.song.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (showAlbum) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 3,
                      child: Text(
                        widget.song.album,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                      ),
                    ),
                  ],
                  if (showSource) ...[
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 58,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            _sourceLabel(),
                            style: const TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 54,
                    child: Text(
                      _formatDuration(widget.song.duration),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                    ),
                  ),
                  SizedBox(
                    width: widget.onRemove != null ? 96 : 68,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        ValueListenableBuilder<List<Song>>(
                          valueListenable: FavoritesManager.favoritesNotifier,
                          builder: (context, favs, _) {
                            final isFav = favs.any((s) => s.id == widget.song.id);
                            return Opacity(
                              opacity: (_hovered || isFav) ? 1.0 : 0.0,
                              child: IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                icon: Icon(
                                  isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                                  size: 18,
                                  color: isFav ? const Color(0xFFEC4899) : Colors.white70,
                                ),
                                onPressed: () => FavoritesManager.toggleFavorite(widget.song),
                              ),
                            );
                          },
                        ),
                        if (widget.onRemove != null)
                          Opacity(
                            opacity: _hovered ? 1.0 : 0.0,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              tooltip: widget.removeTooltip,
                              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                              icon: const Icon(Icons.close_rounded, size: 17, color: Colors.white60),
                              onPressed: widget.onRemove,
                            ),
                          ),
                        Opacity(
                          opacity: _hovered ? 1.0 : 0.0,
                          child: IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            icon: const Icon(Icons.more_horiz_rounded, size: 18, color: Colors.white70),
                            onPressed: () {
                              final box = context.findRenderObject() as RenderBox?;
                              if (box != null) {
                                _showContextMenu(box.localToGlobal(Offset(box.size.width - 24, box.size.height)));
                              }
                            },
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
    );
  }
}
