import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../../services/audio/ear_balance_controller.dart';

/// Generates an in-memory 16-bit stereo PCM WAV containing an alternating
/// Left-only then Right-only 440 Hz chime with smooth cosine envelopes.
Uint8List buildAlternatingChimeWav({
  double frequencyHz = 440.0,
  int sampleRate = 22050,
  double segmentSeconds = 0.65,
}) {
  final segSamples = (sampleRate * segmentSeconds).round();
  final gapSamples = (sampleRate * 0.20).round();
  final tailSamples = (sampleRate * 0.25).round();
  final totalSamples = segSamples * 2 + gapSamples + tailSamples;
  final dataBytes = totalSamples * 4; // 2 channels * 2 bytes (16-bit)

  final buffer = ByteData(44 + dataBytes);
  void writeAscii(int offset, String s) {
    for (var i = 0; i < s.length; i++) {
      buffer.setUint8(offset + i, s.codeUnitAt(i));
    }
  }

  // RIFF/WAVE header
  writeAscii(0, 'RIFF');
  buffer.setUint32(4, 36 + dataBytes, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  buffer.setUint32(16, 16, Endian.little); // PCM chunk size
  buffer.setUint16(20, 1, Endian.little); // PCM format
  buffer.setUint16(22, 2, Endian.little); // Stereo
  buffer.setUint32(24, sampleRate, Endian.little);
  buffer.setUint32(28, sampleRate * 4, Endian.little);
  buffer.setUint16(32, 4, Endian.little); // Block align
  buffer.setUint16(34, 16, Endian.little); // Bits per sample
  writeAscii(36, 'data');
  buffer.setUint32(40, dataBytes, Endian.little);

  const double amplitude = 0.20 * 32767.0; // ~ -14 dBFS gentle level
  final fadeSamples = math.max(1, (sampleRate * 0.025).round());

  double envelope(int index, int length) {
    if (index < fadeSamples) {
      return 0.5 * (1.0 - math.cos(math.pi * index / fadeSamples));
    }
    if (index > length - fadeSamples) {
      final rem = length - index;
      return 0.5 * (1.0 - math.cos(math.pi * rem / fadeSamples));
    }
    return 1.0;
  }

  final rightStart = segSamples + gapSamples;
  final rightEnd = rightStart + segSamples;

  for (var i = 0; i < totalSamples; i++) {
    int leftSample = 0;
    int rightSample = 0;
    if (i < segSamples) {
      final env = envelope(i, segSamples);
      final sine = math.sin(2.0 * math.pi * frequencyHz * i / sampleRate);
      leftSample = (amplitude * env * sine).round().clamp(-32768, 32767);
    } else if (i >= rightStart && i < rightEnd) {
      final local = i - rightStart;
      final env = envelope(local, segSamples);
      final sine = math.sin(2.0 * math.pi * frequencyHz * local / sampleRate);
      rightSample = (amplitude * env * sine).round().clamp(-32768, 32767);
    }
    final byteOffset = 44 + i * 4;
    buffer.setInt16(byteOffset, leftSample, Endian.little);
    buffer.setInt16(byteOffset + 2, rightSample, Endian.little);
  }

  return buffer.buffer.asUint8List();
}

/// Interactive L/R calibration dialog that plays an alternating chime through
/// `EarBalanceController` (passing through native Ear Balance DSP) while the
/// user tunes the dB slider until both ears match.
class EarBalanceCalibrationDialog extends StatefulWidget {
  final double initialBalanceDb;
  final double makeupDb;
  final ValueChanged<double> onBalanceChanged;
  final bool autoPlayTone;

  const EarBalanceCalibrationDialog({
    super.key,
    required this.initialBalanceDb,
    required this.makeupDb,
    required this.onBalanceChanged,
    this.autoPlayTone = true,
  });

  @override
  State<EarBalanceCalibrationDialog> createState() =>
      _EarBalanceCalibrationDialogState();
}

class _EarBalanceCalibrationDialogState
    extends State<EarBalanceCalibrationDialog> {
  late double _balanceDb;
  bool _isPlayingTone = false;

  @override
  void initState() {
    super.initState();
    _balanceDb = widget.initialBalanceDb.clamp(
      -EarBalanceController.maxLimitDb,
      EarBalanceController.maxLimitDb,
    );
    if (widget.autoPlayTone) {
      unawaited(_startTone());
    }
  }

  Future<void> _startTone() async {
    final started = await EarBalanceController.instance.startCalibrationTone(
      buildAlternatingChimeWav(),
    );
    if (mounted) {
      setState(() => _isPlayingTone = started);
    }
  }

  @override
  void dispose() {
    unawaited(EarBalanceController.instance.stopCalibrationTone());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (leftDb, rightDb) = EarBalanceController.computeDisplayPerEarDb(
      _balanceDb,
      widget.makeupDb,
    );
    return AlertDialog(
      backgroundColor: const Color(0xFF1A152B),
      title: const Text(
        'Calibrate by Ear',
        style: TextStyle(color: Colors.white, fontSize: 18),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _isPlayingTone
                  ? 'Playing alternating Left -> Right chime. Adjust until both ears sound equal.'
                  : 'Adjust the slider until Left and Right tones sound equal.',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
            const SizedBox(height: 16),
            Text(
              'L ${leftDb.toStringAsFixed(1)} dB  •  R ${rightDb.toStringAsFixed(1)} dB',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.deepPurpleAccent,
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
            Slider(
              value: _balanceDb,
              min: -EarBalanceController.maxLimitDb,
              max: EarBalanceController.maxLimitDb,
              divisions: 96,
              activeColor: Colors.deepPurpleAccent,
              inactiveColor: Colors.white24,
              onChanged: (val) {
                final snapped = (val * 2).round() / 2.0;
                setState(() => _balanceDb = snapped);
                widget.onBalanceChanged(snapped);
              },
            ),
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    'L +24',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ),
                Flexible(
                  child: Text(
                    'Center',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ),
                Flexible(
                  child: Text(
                    'R +24',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            setState(() => _balanceDb = 0.0);
            widget.onBalanceChanged(0.0);
          },
          child: const Text('Reset'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
