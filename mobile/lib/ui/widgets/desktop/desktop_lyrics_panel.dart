import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/player_handler.dart';
import '../../theme/app_theme.dart';
import '../player/synced_lyrics_embed.dart';

/// Real-time moving & auto-scrolling synced lyrics panel for `DesktopShell`,
/// reusing Mobile's `SyncedLyricsEmbed` for 100% animation parity.
class DesktopLyricsPanel extends StatelessWidget {
  final bool showFullscreenButton;

  const DesktopLyricsPanel({
    super.key,
    this.showFullscreenButton = false,
  });

  @override
  Widget build(BuildContext context) {
    if (!isAudioHandlerInitialized) {
      return const Center(
        child: Text(
          'Lyrics unavailable',
          style: TextStyle(color: AppColors.textMuted, fontSize: 13),
        ),
      );
    }

    return ValueListenableBuilder<Song?>(
      valueListenable: audioHandler.currentSongNotifier,
      builder: (context, song, _) {
        if (song == null) {
          return const Center(
            child: Text(
              'Play a song to see synced lyrics',
              style: TextStyle(color: AppColors.textMuted, fontSize: 13),
            ),
          );
        }
        return ValueListenableBuilder<String?>(
          valueListenable: audioHandler.currentLyricsNotifier,
          builder: (context, lyrics, _) {
            final text = lyrics ?? audioHandler.lyricsStateNotifier.value.lyrics;
            if (text == null || text.trim().isEmpty) {
              return const Center(
                child: Text(
                  'No synced lyrics available',
                  style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                ),
              );
            }
            return SyncedLyricsEmbed(
              key: ValueKey('${song.id}_${text.hashCode}'),
              lyrics: text,
              song: song,
              showFullscreenButton: showFullscreenButton,
            );
          },
        );
      },
    );
  }
}
