import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../../services/storage/settings_manager.dart';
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
              _buildSectionHeader('AUDIO CROSSFADE', Icons.linear_scale_rounded),
              const SizedBox(height: 10),
              _buildCrossfadeCard(context),
              if (!kIsWeb && Platform.isAndroid) ...[
                const SizedBox(height: 20),
                _buildSectionHeader('10-BAND EQUALIZER & DSP', Icons.tune_rounded),
                const SizedBox(height: 10),
                const EqualizerSettingsCard(),
                const SizedBox(height: 20),
                _buildSectionHeader('EARBUD STEREO BALANCE', Icons.headphones_rounded),
                const SizedBox(height: 10),
                const StereoBalanceCard(),
              ] else ...[
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A152B),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
                  ),
                  child: Text(
                    '10-Band Hardware Equalizer, Bass Boost, and 3D Spatial DSP run on Android audio hardware. Audio Crossfade is active on all platforms.',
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

  Widget _buildCrossfadeCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1A152B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: ValueListenableBuilder<int>(
        valueListenable: SettingsManager.crossfadeDurationNotifier,
        builder: (context, seconds, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Track Transition Time',
                    style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xFFA855F7).withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      seconds == 0 ? 'Gapless (Off)' : '${seconds}s Crossfade',
                      style: const TextStyle(
                        color: Color(0xFF818CF8),
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'Smoothly overlaps the trailing audio of the ending track with the next song.',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
              ),
              const SizedBox(height: 12),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: const Color(0xFFA855F7),
                  inactiveTrackColor: const Color(0xFF1E293B),
                  thumbColor: Colors.white,
                  overlayColor: const Color(0xFFA855F7).withValues(alpha: 0.2),
                ),
                child: Slider(
                  value: seconds.toDouble(),
                  min: 0,
                  max: 12,
                  divisions: 12,
                  onChanged: (val) => SettingsManager.setCrossfadeSeconds(val.toInt()),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
