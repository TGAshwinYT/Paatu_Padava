import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../widgets/mini_player.dart';
import '../../widgets/player/stereo_balance_card.dart';
import '../../widgets/settings/equalizer_settings_card.dart';

class EqualizerSettingsScreen extends StatelessWidget {
  const EqualizerSettingsScreen({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: const Color(0xFF161224),
        elevation: 0,
        title: const Text(
          '10-Band Equalizer & FX',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18),
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 120),
            children: [
              if (!kIsWeb) ...[
                _buildSectionHeader('10-BAND EQUALIZER & DSP', Icons.tune_rounded),
                const SizedBox(height: 10),
                const EqualizerSettingsCard(),
                if (Platform.isAndroid) ...[
                  const SizedBox(height: 20),
                  _buildSectionHeader('EARBUD STEREO BALANCE', Icons.headphones_rounded),
                  const SizedBox(height: 10),
                  const StereoBalanceCard(),
                ],
              ] else ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A152B),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
                  ),
                  child: Text(
                    '10-Band Equalizer and DSP effects are available on mobile and desktop apps.',
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.72), fontSize: 12),
                  ),
                ),
              ],
            ],
          ),
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: MiniPlayer(),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, color: const Color(0xFFA855F7), size: 18),
        const SizedBox(width: 8),
        Text(
          title,
          style: const TextStyle(
            color: Color(0xFF818CF8),
            fontSize: 12,
            fontWeight: FontWeight.bold,
            letterSpacing: 1.1,
          ),
        ),
      ],
    );
  }
}
