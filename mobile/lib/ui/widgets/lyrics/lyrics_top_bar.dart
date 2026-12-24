import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../../domain/models/lyrics_state.dart';
import '../../../services/audio/player_handler.dart';
import '../../theme/app_dimensions.dart';

class LyricsTopBar extends StatelessWidget {
  final Song? song;
  final bool isLrc;
  final bool isFullscreen;
  final bool isSyncAdjusterOpen;
  final VoidCallback onOpenWrongLyricsPicker;
  final VoidCallback onToggleFullscreen;
  final VoidCallback? onToggleSyncAdjuster;
  final VoidCallback onCollapse;

  const LyricsTopBar({
    super.key,
    required this.song,
    required this.isLrc,
    required this.isFullscreen,
    this.isSyncAdjusterOpen = false,
    required this.onOpenWrongLyricsPicker,
    required this.onToggleFullscreen,
    this.onToggleSyncAdjuster,
    required this.onCollapse,
  });

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final isCompactHeight = AppDimensions.isCompactHeight(context);

    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          padding: EdgeInsets.only(
            top: mediaQuery.padding.top + (isCompactHeight ? 4 : 8),
            bottom: isCompactHeight ? 6 : 12,
            left: 12 + mediaQuery.padding.left,
            right: 12 + mediaQuery.padding.right,
          ),
          decoration: BoxDecoration(
            color: const Color(0xFF0D0B14).withValues(alpha: 0.65),
            border: Border(
              bottom: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
            ),
          ),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white, size: 28),
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                padding: const EdgeInsets.all(4),
                visualDensity: VisualDensity.compact,
                tooltip: 'Collapse Lyrics',
                onPressed: onCollapse,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      song?.title ?? 'Lyrics',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      song?.artist ?? 'Unknown Artist',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),

              // Dual-Language Selector Pill (Default Script vs Romanized English)
              ValueListenableBuilder<DualLyrics?>(
                valueListenable: audioHandler.dualLyricsNotifier,
                builder: (context, dualLyrics, _) {
                  if (dualLyrics == null || !dualLyrics.hasMultipleVariants) {
                    return const SizedBox.shrink();
                  }

                  return ValueListenableBuilder<LyricsLanguage>(
                    valueListenable: audioHandler.lyricsLanguageNotifier,
                    builder: (context, activeLang, _) {
                      final isEnglish = activeLang == LyricsLanguage.english;
                      final nativeLabel = switch (dualLyrics.detectedScript) {
                        'tamil' => 'தமிழ்',
                        'devanagari' => 'हिन्दी',
                        'telugu' => 'తెలుగు',
                        'malayalam' => 'മലയാളം',
                        'kannada' => 'ಕನ್ನಡ',
                        _ => 'Default',
                      };
                      final romanLabel = switch (dualLyrics.detectedScript) {
                        'tamil' => 'Tanglish',
                        'devanagari' => 'Hinglish',
                        'telugu' => 'Tenglish',
                        _ => 'English',
                      };

                      return Container(
                        margin: const EdgeInsets.only(right: 6),
                        height: 30,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(15),
                          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => audioHandler.setLyricsLanguage(LyricsLanguage.defaultLang),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: !isEnglish ? const Color(0xFFA855F7) : Colors.transparent,
                                  borderRadius: BorderRadius.circular(15),
                                ),
                                child: Text(
                                  nativeLabel,
                                  style: TextStyle(
                                    color: !isEnglish ? Colors.white : Colors.white60,
                                    fontSize: 11,
                                    fontWeight: !isEnglish ? FontWeight.bold : FontWeight.normal,
                                  ),
                                ),
                              ),
                            ),
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => audioHandler.setLyricsLanguage(LyricsLanguage.english),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: isEnglish ? const Color(0xFFA855F7) : Colors.transparent,
                                  borderRadius: BorderRadius.circular(15),
                                ),
                                child: Text(
                                  romanLabel,
                                  style: TextStyle(
                                    color: isEnglish ? Colors.white : Colors.white60,
                                    fontSize: 11,
                                    fontWeight: isEnglish ? FontWeight.bold : FontWeight.normal,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),

              // Wrong Lyrics Picker / Manual Search
              IconButton(
                icon: const Icon(
                  Icons.manage_search_rounded,
                  color: Colors.white70,
                  size: 22,
                ),
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                padding: const EdgeInsets.all(6),
                visualDensity: VisualDensity.compact,
                tooltip: 'Wrong Lyrics? Search Alternatives',
                onPressed: onOpenWrongLyricsPicker,
              ),
              const SizedBox(width: 2),

              // Sync Timing Offset Adjuster (only when lyrics are synchronized)
              if (isLrc && onToggleSyncAdjuster != null)
                ValueListenableBuilder<int>(
                  valueListenable: audioHandler.lyricsOffsetMsNotifier,
                  builder: (context, offsetMs, _) {
                    final hasOffset = offsetMs != 0;
                    final isActive = isSyncAdjusterOpen || hasOffset;
                    return IconButton(
                      icon: Icon(
                        Icons.tune_rounded,
                        color: isActive ? const Color(0xFF06B6D4) : Colors.white70,
                        size: 20,
                      ),
                      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                      padding: const EdgeInsets.all(6),
                      visualDensity: VisualDensity.compact,
                      tooltip: hasOffset
                          ? 'Lyrics Offset: ${(offsetMs / 1000).toStringAsFixed(1)}s (Tap to Adjust)'
                          : 'Adjust Sync Timing',
                      onPressed: onToggleSyncAdjuster,
                    );
                  },
                ),
              if (isLrc && onToggleSyncAdjuster != null)
                const SizedBox(width: 2),

              // Karaoke Sing-Along Mode Toggle Button (Android-only native DSP)
              if (defaultTargetPlatform == TargetPlatform.android) ...[
                ValueListenableBuilder<bool>(
                  valueListenable: audioHandler.isKaraokeModeNotifier,
                  builder: (context, isKaraoke, _) {
                    return IconButton(
                      icon: Icon(
                        isKaraoke ? Icons.mic_external_on_rounded : Icons.mic_none_rounded,
                        color: isKaraoke ? const Color(0xFF06B6D4) : Colors.white70,
                        size: 22,
                      ),
                      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                      padding: const EdgeInsets.all(6),
                      visualDensity: VisualDensity.compact,
                      tooltip: isKaraoke ? 'Exit Karaoke Mode' : 'Enter Karaoke Sing-Along Mode',
                      onPressed: () => audioHandler.toggleKaraokeMode(),
                    );
                  },
                ),
                const SizedBox(width: 2),
              ],

              // Always-visible Fullscreen Toggle (⛶)
              IconButton(
                icon: Icon(
                  isFullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                  color: Colors.white,
                  size: 24,
                ),
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                padding: const EdgeInsets.all(6),
                visualDensity: VisualDensity.compact,
                tooltip: isFullscreen ? 'Exit Fullscreen' : 'Enter Fullscreen',
                onPressed: onToggleFullscreen,
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }
}
