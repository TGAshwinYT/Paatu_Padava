import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../../services/storage/favorites_manager.dart';
import '../../theme/app_theme.dart';

/// Action buttons row (Favorite, Play/Pause, Next) for [MiniPlayer].
class MiniPlayerActions extends StatefulWidget {
  final Song song;
  final PaatuAudioHandler audioHandler;

  const MiniPlayerActions({
    super.key,
    required this.song,
    required this.audioHandler,
  });

  @override
  State<MiniPlayerActions> createState() => _MiniPlayerActionsState();
}

class _MiniPlayerActionsState extends State<MiniPlayerActions> {
  late Stream<PlayerState> _playerStateStream;

  @override
  void initState() {
    super.initState();
    _playerStateStream = widget.audioHandler.playerFacade.playerStateStream;
  }

  @override
  void didUpdateWidget(covariant MiniPlayerActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.audioHandler != widget.audioHandler) {
      _playerStateStream = widget.audioHandler.playerFacade.playerStateStream;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCompact = AppDimensions.isCompact(context);
    final density = isCompact ? VisualDensity.compact : VisualDensity.standard;
    final padding = isCompact ? EdgeInsets.zero : const EdgeInsets.all(8.0);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ValueListenableBuilder<List<Song>>(
          valueListenable: FavoritesManager.favoritesNotifier,
          builder: (context, _, __) {
            final isFav = FavoritesManager.isFavorite(widget.song.id);
            return IconButton(
              visualDensity: density,
              padding: padding,
              icon: Icon(
                isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                size: isCompact ? 20 : 22,
                color: isFav ? const Color(0xFFEC4899) : Colors.white60,
              ),
              onPressed: () {
                HapticFeedback.lightImpact();
                FavoritesManager.toggleFavorite(widget.song);
              },
            );
          },
        ),
        StreamBuilder<PlayerState>(
          stream: _playerStateStream,
          builder: (context, snapshot) {
            final state = snapshot.data;
            final playing = state?.playing ?? false;
            final processing = state?.processingState;

            if (processing == ProcessingState.loading ||
                processing == ProcessingState.buffering) {
              return IconButton(
                visualDensity: density,
                padding: padding,
                icon: SizedBox(
                  width: isCompact ? 18 : 20,
                  height: isCompact ? 18 : 20,
                  child: const CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFFA855F7),
                  ),
                ),
                onPressed: playing
                    ? () {
                        HapticFeedback.lightImpact();
                        widget.audioHandler.pause();
                      }
                    : null,
              );
            }

            return IconButton(
              visualDensity: density,
              padding: padding,
              icon: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: Colors.white,
                size: isCompact ? 26 : 28,
              ),
              onPressed: () {
                HapticFeedback.lightImpact();
                if (playing) {
                  widget.audioHandler.pause();
                } else {
                  widget.audioHandler.play();
                }
              },
            );
          },
        ),
        IconButton(
          visualDensity: density,
          padding: padding,
          icon: Icon(
            Icons.skip_next_rounded,
            color: Colors.white70,
            size: isCompact ? 24 : 26,
          ),
          onPressed: () {
            HapticFeedback.lightImpact();
            widget.audioHandler.skipToNext();
          },
        ),
      ],
    );
  }
}
