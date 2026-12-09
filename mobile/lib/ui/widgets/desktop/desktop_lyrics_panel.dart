import 'package:flutter/material.dart';
import '../../../domain/models/lyrics_state.dart';
import '../../../services/audio/player_handler.dart';
import '../../theme/app_theme.dart';

/// Compact right-panel Lyrics viewer for `DesktopShell` with isolated repaints.
class DesktopLyricsPanel extends StatelessWidget {
  const DesktopLyricsPanel({super.key});

  String _cleanLyrics(String raw) {
    return raw
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'\[\d{1,2}:\d{2}(?:\.\d{1,3})?\]'), '').trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  }

  @override
  Widget build(BuildContext context) {
    if (!isAudioHandlerInitialized) {
      return const Center(
        child: Text('Lyrics unavailable', style: TextStyle(color: AppColors.textMuted)),
      );
    }

    return RepaintBoundary(
      child: ValueListenableBuilder<LyricsState>(
        valueListenable: audioHandler.lyricsStateNotifier,
        builder: (context, state, _) {
          if (state.status == LyricsStatus.loading) {
            return const Center(
              child: CircularProgressIndicator(color: AppColors.neonViolet, strokeWidth: 2.5),
            );
          }

          final raw = state.lyrics;
          if (raw != null && raw.trim().isNotEmpty) {
            final text = _cleanLyrics(raw);
            return SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Text(
                text.isNotEmpty ? text : raw,
                style: const TextStyle(
                  color: AppColors.textWhite,
                  fontSize: 14,
                  height: 1.65,
                ),
              ),
            );
          }

          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'No lyrics found for this track.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textMuted, fontSize: 13),
              ),
            ),
          );
        },
      ),
    );
  }
}
