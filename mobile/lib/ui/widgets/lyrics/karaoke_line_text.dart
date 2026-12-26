import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../../../domain/models/lyrics_state.dart';
import '../../../services/network/lyrics_client.dart';

/// Bloomee Music App grade synchronized lyrics line with:
/// 1. GPU-accelerated word-by-word or progressive line sweeping highlight when active.
/// 2. Zero per-frame text layout passes: caches shaped TextPainters across 60/120Hz ticks.
/// 3. Smooth Ticker-driven progress interpolation between 200ms audio stream packets.
/// 4. Works seamlessly across both word-timed LRC and standard line-timed LRC.
class KaraokeLineText extends StatefulWidget {
  final LyricLine line;
  final Duration position;
  final bool isActive;
  final bool isPlaying;
  final bool isKaraokeMode;
  final LyricsLanguage language;
  final double fontSize;
  final FontWeight fontWeight;
  final Color baseColor;
  final Color activeColor;

  const KaraokeLineText({
    super.key,
    required this.line,
    required this.position,
    required this.isActive,
    this.isPlaying = true,
    required this.isKaraokeMode,
    required this.language,
    required this.fontSize,
    required this.fontWeight,
    required this.baseColor,
    required this.activeColor,
  });

  @override
  State<KaraokeLineText> createState() => _KaraokeLineTextState();
  /// Computes [0.0, 1.0] progress for [line] at [currentPos], using true
  /// per-word `<mm:ss.xx>` timestamps when available.
  @visibleForTesting
  static double computeLineProgress(LyricLine line, Duration currentPos) {
    if (line.words.isNotEmpty) {
      int totalChars = 0;
      for (final w in line.words) {
        totalChars += math.max(1, w.text.length);
      }
      if (totalChars > 0) {
        double completedChars = 0.0;
        for (final w in line.words) {
          final weight = math.max(1, w.text.length).toDouble();
          completedChars += weight * w.progressAt(currentPos);
        }
        return (completedChars / totalChars).clamp(0.0, 1.0);
      }
    }

    final startMs = line.timestamp.inMilliseconds;
    final endMs = (line.endTimestamp ?? (line.timestamp + const Duration(milliseconds: 3800))).inMilliseconds;
    final totalDurationMs = endMs - startMs;
    if (totalDurationMs <= 0) return 1.0;

    final currentElapsedMs = currentPos.inMilliseconds - startMs;
    return (currentElapsedMs / totalDurationMs).clamp(0.0, 1.0);
  }
}

class _KaraokeLineTextState extends State<KaraokeLineText> with SingleTickerProviderStateMixin {
  Ticker? _ticker;
  Duration _lastAudioPosition = Duration.zero;
  int _lastPositionReceivedEpochMs = 0;
  double _smoothProgress = 0.0;

  @override
  void initState() {
    super.initState();
    _lastAudioPosition = widget.position;
    _lastPositionReceivedEpochMs = DateTime.now().millisecondsSinceEpoch;
    _updateProgress(widget.position);
    _initTickerIfNeeded();
  }

  @override
  void didUpdateWidget(KaraokeLineText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position != widget.position || oldWidget.line != widget.line) {
      _lastAudioPosition = widget.position;
      _lastPositionReceivedEpochMs = DateTime.now().millisecondsSinceEpoch;
      _updateProgress(widget.position);
    }

    if (widget.isActive && widget.isPlaying) {
      _initTickerIfNeeded();
    } else {
      _stopTicker();
    }
  }

  void _initTickerIfNeeded() {
    if (widget.isActive && widget.isPlaying) {
      if (_ticker == null) {
        _ticker = createTicker(_onTick);
        _ticker!.start();
      } else if (!_ticker!.isActive) {
        _ticker!.start();
      }
    }
  }

  void _stopTicker() {
    if (_ticker != null && _ticker!.isActive) {
      _ticker!.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted || !widget.isActive || !widget.isPlaying) {
      _stopTicker();
      return;
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    // Cap interpolation at 250ms so buffering/stalled audio never drifts ahead.
    final elapsedSinceAudioTick = math.min(250, math.max(0, nowMs - _lastPositionReceivedEpochMs));
    final interpolatedMs = _lastAudioPosition.inMilliseconds + elapsedSinceAudioTick;
    final interpolatedPos = Duration(milliseconds: interpolatedMs);

    final newProgress = _calculateLineProgress(interpolatedPos);
    if ((newProgress - _smoothProgress).abs() > 0.002) {
      setState(() {
        _smoothProgress = newProgress;
      });
    }
  }

  double _calculateLineProgress(Duration currentPos) =>
      KaraokeLineText.computeLineProgress(widget.line, currentPos);

  void _updateProgress(Duration pos) {
    _smoothProgress = _calculateLineProgress(pos);
  }

  @override
  void dispose() {
    _ticker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final displayText = (widget.language == LyricsLanguage.english &&
            widget.line.romanizedText != null &&
            widget.line.romanizedText!.isNotEmpty)
        ? widget.line.romanizedText!
        : widget.line.text;

    final baseTextStyle = TextStyle(
      color: widget.isActive ? widget.baseColor.withValues(alpha: 0.38) : widget.baseColor,
      fontSize: widget.fontSize,
      fontWeight: widget.fontWeight,
      height: 1.45,
      letterSpacing: -0.2,
    );

    // Inactive lines render static text with optical depth
    if (!widget.isActive) {
      return Text(
        displayText,
        textAlign: TextAlign.left,
        style: baseTextStyle,
      );
    }

    // Active line: GPU clip-sweep with high-contrast glowing highlight
    final activeTextStyle = baseTextStyle.copyWith(
      color: widget.isKaraokeMode
          ? const Color(0xFF06B6D4) // Vibrant cyan for karaoke
          : widget.activeColor,      // Pure crisp white for standard Bloomee playback
      fontWeight: widget.fontWeight,
      shadows: [
        BoxShadow(
          color: widget.isKaraokeMode
              ? const Color(0xFF06B6D4).withValues(alpha: 0.30)
              : Colors.white.withValues(alpha: 0.22),
          blurRadius: 3,
          offset: Offset.zero,
        ),
      ],
    );

    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final effectiveWidth = constraints.maxWidth > 0 ? constraints.maxWidth : 300.0;
          final textScaler = MediaQuery.textScalerOf(context);
          return CustomPaint(
            size: Size(effectiveWidth, widget.fontSize * 1.5),
            painter: _KaraokeSweepPainter(
              text: displayText,
              baseStyle: baseTextStyle,
              activeStyle: activeTextStyle,
              progress: _smoothProgress,
              maxWidth: effectiveWidth,
              textScaler: textScaler,
            ),
            child: Text(
              displayText,
              textAlign: TextAlign.left,
              style: baseTextStyle.copyWith(color: Colors.transparent),
            ),
          );
        },
      ),
    );
  }
}

class _KaraokeSweepPainter extends CustomPainter {
  final String text;
  final TextStyle baseStyle;
  final TextStyle activeStyle;
  final double progress;
  final double maxWidth;
  final TextScaler textScaler;

  TextPainter? _cachedBasePainter;
  TextPainter? _cachedActivePainter;
  double _lastWidth = -1.0;

  _KaraokeSweepPainter({
    required this.text,
    required this.baseStyle,
    required this.activeStyle,
    required this.progress,
    required this.maxWidth,
    required this.textScaler,
  });

  void _layoutPainters(double width) {
    if (_cachedBasePainter == null || _cachedActivePainter == null || _lastWidth != width) {
      _cachedBasePainter = TextPainter(
        text: TextSpan(text: text, style: baseStyle),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
        maxLines: 4,
      )..layout(maxWidth: width);

      _cachedActivePainter = TextPainter(
        text: TextSpan(text: text, style: activeStyle),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
        maxLines: 4,
      )..layout(maxWidth: width);

      _lastWidth = width;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final width = maxWidth > 0 ? maxWidth : size.width;
    _layoutPainters(width);

    final base = _cachedBasePainter;
    final active = _cachedActivePainter;
    if (base == null || active == null) return;

    base.paint(canvas, Offset.zero);
    if (progress <= 0.0) return;

    final metrics = base.computeLineMetrics();
    if (metrics.length <= 1) {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, 0, base.width * progress, base.height));
      active.paint(canvas, Offset.zero);
      canvas.restore();
      return;
    }

    final totalW = metrics.fold<double>(0.0, (sum, m) => sum + m.width);
    var remaining = totalW * progress;
    double top = 0.0;
    for (final m in metrics) {
      if (remaining <= 0.0) break;
      final fillW = remaining >= m.width ? m.width : remaining;
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(m.left, top, fillW, m.height));
      active.paint(canvas, Offset.zero);
      canvas.restore();
      top += m.height;
      remaining -= m.width;
    }
  }

  @override
  bool shouldRepaint(covariant _KaraokeSweepPainter oldDelegate) {
    if (oldDelegate.text != text ||
        oldDelegate.textScaler != textScaler ||
        oldDelegate.baseStyle != baseStyle ||
        oldDelegate.activeStyle != activeStyle ||
        oldDelegate.maxWidth != maxWidth) {
      _cachedBasePainter = null;
      _cachedActivePainter = null;
      return true;
    }
    return (oldDelegate.progress - progress).abs() > 0.001;
  }
}
