import 'package:flutter/material.dart';
import '../../../data/repositories/song_repository.dart';
import '../../../domain/models/song.dart';
import '../../../services/audio/ear_balance_controller.dart';
import '../../../services/platform/artist_sanitizer.dart';
import '../../../services/storage/download_manager.dart';
import '../../../services/storage/favorites_manager.dart';
import '../artist_picker_sheet.dart';

/// Song title, interactive artist list, quality badge, and favorite button for [FullPlayerScreen].
class FullPlayerTrackMeta extends StatelessWidget {
  final Song song;

  const FullPlayerTrackMeta({
    super.key,
    required this.song,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                song.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Builder(
                builder: (context) {
                  final artists = ArtistSanitizer.extractAllGenuineArtists(song.artist);
                  if (artists.isEmpty) {
                    return const Text(
                      'Unknown Artist',
                      style: TextStyle(color: Color(0xFF94A3B8), fontSize: 15),
                    );
                  }
                  return ShaderMask(
                    shaderCallback: (Rect bounds) {
                      return const LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [Colors.white, Colors.white, Colors.transparent],
                        stops: [0.0, 0.90, 1.0],
                      ).createShader(bounds);
                    },
                    blendMode: BlendMode.dstIn,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      child: Row(
                        children: [
                          for (int i = 0; i < artists.length; i++) ...[
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                final artist = artists[i];
                                final isPrimary = artist.toLowerCase() == song.primaryArtist.toLowerCase();
                                final norm = SongRepository.normalizeArtist(artist);
                                ArtistPickerSheet.navigateToArtist(
                                  context,
                                  artistName: artist,
                                  artistId: isPrimary ? (song.artistId ?? '') : '',
                                  imageUrl: SongRepository.verifiedArtistAvatars[norm] ?? '',
                                );
                              },
                              child: Text(
                                artists[i],
                                style: const TextStyle(
                                  color: Color(0xFF94A3B8),
                                  fontSize: 15,
                                  decoration: TextDecoration.underline,
                                  decorationColor: Color(0x3394A3B8),
                                ),
                              ),
                            ),
                            if (i < artists.length - 1)
                              const Text(
                                ', ',
                                style: TextStyle(color: Color(0xFF64748B), fontSize: 15),
                              ),
                          ],
                          if (artists.length > 1) ...[
                            const SizedBox(width: 6),
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => ArtistPickerSheet.show(context, song: song),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(
                                  Icons.more_horiz_rounded,
                                  color: Color(0xFF94A3B8),
                                  size: 14,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 6),
              Builder(
                builder: (context) {
                  final isDownloaded = song.isDownloaded ||
                      song.source == 'offline' ||
                      song.localFilePath != null ||
                      DownloadManager.isDownloaded(song.id);

                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                    decoration: BoxDecoration(
                      color: isDownloaded
                          ? const Color(0xFF10B981).withValues(alpha: 0.12)
                          : Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: isDownloaded
                            ? const Color(0xFF10B981).withValues(alpha: 0.45)
                            : const Color(0xFF818CF8).withValues(alpha: 0.25),
                      ),
                    ),
                    child: isDownloaded
                        ? const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.download_done_rounded, size: 10, color: Color(0xFF34D399)),
                              SizedBox(width: 3.5),
                              Text(
                                'LOSSLESS',
                                style: TextStyle(
                                  color: Color(0xFF34D399),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.8,
                                ),
                              ),
                            ],
                          )
                        : Text(
                            song.streamUrl?.contains('_160.') == true
                                ? '160 KBPS • AAC'
                                : (song.streamUrl?.contains('_96.') == true
                                    ? '96 KBPS'
                                    : (song.streamUrl?.contains('saavncdn.com') == true
                                        ? '320 KBPS • HQ'
                                        : (song.source == 'youtube'
                                            ? (song.streamUrl?.isNotEmpty == true
                                                ? 'YOUTUBE'
                                                : 'STREAM')
                                            : '320 KBPS • HQ'))),
                            style: const TextStyle(
                              color: Color(0xFF818CF8),
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.8,
                            ),
                          ),
                  );
                },
              ),
              ValueListenableBuilder<double>(
                valueListenable: EarBalanceController.instance.effectiveBalanceDbNotifier,
                builder: (context, effDb, _) {
                  if (effDb.abs() < 0.5) return const SizedBox.shrink();
                  final isWarn = effDb.abs() > EarBalanceController.safeLimitDb;
                  final label = effDb > 0
                      ? 'R +${effDb.toStringAsFixed(1)} dB'
                      : 'L +${effDb.abs().toStringAsFixed(1)} dB';
                  return Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isWarn ? Icons.warning_amber_rounded : Icons.headphones_rounded,
                          size: 11,
                          color: isWarn ? const Color(0xFFF59E0B) : const Color(0xFF06B6D4),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          label,
                          style: TextStyle(
                            color: isWarn ? const Color(0xFFF59E0B) : const Color(0xFF06B6D4),
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        ValueListenableBuilder<List<Song>>(
          valueListenable: FavoritesManager.favoritesNotifier,
          builder: (context, _, __) {
            final isFav = FavoritesManager.isFavorite(song.id);
            return IconButton(
              icon: Icon(
                isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                color: isFav ? const Color(0xFFEC4899) : Colors.white70,
                size: 28,
              ),
              onPressed: () => FavoritesManager.toggleFavorite(song),
            );
          },
        ),
      ],
    );
  }
}
