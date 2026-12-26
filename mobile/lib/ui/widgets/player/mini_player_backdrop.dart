import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../../domain/models/song.dart';
import '../cover_art_image.dart';

/// Soft blurred cover-art backdrop with a dark glass scrim behind the MiniPlayer,
/// keeping text and controls high-contrast without affecting layout sizing.
class MiniPlayerBackdrop extends StatelessWidget {
  final Song song;

  const MiniPlayerBackdrop({
    super.key,
    required this.song,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(
              sigmaX: 22,
              sigmaY: 22,
              tileMode: TileMode.clamp,
            ),
            child: Transform.scale(
              scale: 1.15,
              child: CoverArtImage(
                song: song,
                fit: BoxFit.cover,
                memCacheWidth: 96,
                memCacheHeight: 96,
                errorWidget: const ColoredBox(color: Color(0xFF1A152B)),
              ),
            ),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Colors.black.withValues(alpha: 0.45),
                Colors.black.withValues(alpha: 0.62),
              ],
            ),
          ),
        ),
        Positioned(
          top: 0,
          left: 24,
          right: 24,
          child: Container(
            height: 0.5,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  Colors.white.withValues(alpha: 0.0),
                  Colors.white.withValues(alpha: 0.18),
                  Colors.white.withValues(alpha: 0.0),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
