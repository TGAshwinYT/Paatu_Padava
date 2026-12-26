import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Compact 4-bar animated now-playing indicator shown beside the song title
/// while audio is actively playing (hidden when paused, matching BloomeeTunes).
class MiniPlayerWave extends StatefulWidget {
  final bool isPlaying;
  final Color color;
  final Size size;

  const MiniPlayerWave({
    super.key,
    required this.isPlaying,
    this.color = Colors.white,
    this.size = const Size(16, 13),
  });

  @override
  State<MiniPlayerWave> createState() => _MiniPlayerWaveState();
}

class _MiniPlayerWaveState extends State<MiniPlayerWave>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant MiniPlayerWave oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (widget.isPlaying && !disableAnimations) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isPlaying) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(right: 6.0),
      child: RepaintBoundary(
        child: CustomPaint(
          key: const ValueKey('mini_player_wave_paint'),
          size: widget.size,
          painter: _MiniWavePainter(
            animation: _controller,
            color: widget.color,
          ),
        ),
      ),
    );
  }
}

class _MiniWavePainter extends CustomPainter {
  final Animation<double> animation;
  final Color color;

  _MiniWavePainter({
    required this.animation,
    required this.color,
  }) : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    const barCount = 4;
    final spacing = size.width / barCount;
    for (int i = 0; i < barCount; i++) {
      final phase = i * 0.8;
      final amplitude = size.height * 0.42;
      final wave = math.sin((animation.value * 2 * math.pi) + phase);
      final barHeight = (amplitude * (wave + 1) / 2) + (size.height * 0.16);
      final x = (i * spacing) + spacing / 2;
      canvas.drawLine(
        Offset(x, (size.height - barHeight) / 2),
        Offset(x, (size.height + barHeight) / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_MiniWavePainter oldDelegate) =>
      oldDelegate.animation != animation || oldDelegate.color != color;
}
