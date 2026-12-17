import 'package:flutter/material.dart';
import '../../../services/audio/player_handler.dart';

/// Floating live sync-timing offset pill for adjusting LRC lyric timestamps.
class LyricsSyncAdjusterBar extends StatelessWidget {
  final VoidCallback onClose;

  const LyricsSyncAdjusterBar({
    super.key,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF161224).withValues(alpha: 0.90),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.4),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ValueListenableBuilder<int>(
          valueListenable: audioHandler.lyricsOffsetMsNotifier,
          builder: (context, offsetMs, _) {
            final seconds = offsetMs / 1000.0;
            final offsetLabel = offsetMs == 0
                ? '±0.0s'
                : '${offsetMs > 0 ? "+" : ""}${seconds.toStringAsFixed(1)}s';

            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _syncStepButton(
                  label: '-0.5s',
                  onTap: () => audioHandler.adjustLyricsOffset(-500),
                ),
                const SizedBox(width: 4),
                _syncStepButton(
                  label: '-0.1s',
                  onTap: () => audioHandler.adjustLyricsOffset(-100),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: GestureDetector(
                    onTap: offsetMs != 0 ? () => audioHandler.resetLyricsOffset() : null,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
                      decoration: BoxDecoration(
                        color: offsetMs != 0
                            ? const Color(0xFF06B6D4).withValues(alpha: 0.20)
                            : Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: offsetMs != 0
                              ? const Color(0xFF06B6D4).withValues(alpha: 0.45)
                              : Colors.white.withValues(alpha: 0.10),
                        ),
                      ),
                      child: Text(
                        offsetMs != 0 ? 'Sync: $offsetLabel (Tap Reset)' : 'Sync: ±0.0s',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: offsetMs != 0 ? const Color(0xFF06B6D4) : Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                _syncStepButton(
                  label: '+0.1s',
                  onTap: () => audioHandler.adjustLyricsOffset(100),
                ),
                const SizedBox(width: 4),
                _syncStepButton(
                  label: '+0.5s',
                  onTap: () => audioHandler.adjustLyricsOffset(500),
                ),
                const SizedBox(width: 4),
                IconButton(
                  icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 18),
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  padding: EdgeInsets.zero,
                  tooltip: 'Close Adjuster',
                  onPressed: onClose,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _syncStepButton({required String label, required VoidCallback onTap}) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
