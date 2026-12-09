import 'package:flutter/material.dart';
import '../../../services/storage/settings_manager.dart';
import '../../theme/app_theme.dart';

/// Bluetooth A2DP and Hardware DAC/AAudio latency calibration sliders for [PartyModeSheet].
class PartyLatencySliders extends StatelessWidget {
  const PartyLatencySliders({super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ValueListenableBuilder<int>(
          valueListenable: SettingsManager.bluetoothDelayMsNotifier,
          builder: (context, delayMs, _) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          const Icon(Icons.bluetooth_audio_rounded, color: AppColors.neonViolet, size: 18),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Bluetooth Output Delay',
                              style: textTheme.titleSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.bold),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      '${delayMs > 0 ? "+" : ""}${delayMs}ms',
                      style: textTheme.labelLarge?.copyWith(
                        color: delayMs == 0 ? Colors.white70 : AppColors.neonViolet,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Compensates for wireless earphone hardware latency so your audio stays locked with speakers.',
                  style: textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
                ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: AppColors.neonViolet,
                    inactiveTrackColor: Colors.white12,
                    thumbColor: AppColors.neonViolet,
                    overlayColor: AppColors.neonViolet.withValues(alpha: 0.2),
                  ),
                  child: Slider(
                    value: delayMs.toDouble(),
                    min: -500,
                    max: 500,
                    divisions: 100,
                    onChanged: (val) => SettingsManager.setBluetoothDelayMs(val.round()),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _PresetChip(
                      label: '0ms (Speaker)',
                      selected: delayMs == 0,
                      accent: AppColors.neonViolet,
                      onTap: () => SettingsManager.setBluetoothDelayMs(0),
                    ),
                    _PresetChip(
                      label: '+120ms (SBC)',
                      selected: delayMs == 120,
                      accent: AppColors.neonViolet,
                      onTap: () => SettingsManager.setBluetoothDelayMs(120),
                    ),
                    _PresetChip(
                      label: '+200ms (AAC/TWS)',
                      selected: delayMs == 200,
                      accent: AppColors.neonViolet,
                      onTap: () => SettingsManager.setBluetoothDelayMs(200),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        ValueListenableBuilder<int>(
          valueListenable: SettingsManager.hardwareAudioLatencyMsNotifier,
          builder: (context, latencyMs, _) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          const Icon(Icons.tune_rounded, color: AppColors.electricCyan, size: 18),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Hardware DAC / AAudio Calibration',
                              style: textTheme.titleSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.bold),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      '${latencyMs > 0 ? "+" : ""}${latencyMs}ms',
                      style: textTheme.labelLarge?.copyWith(
                        color: latencyMs == 0 ? Colors.white70 : AppColors.electricCyan,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Compensates for per-device Android OpenSL ES / AAudio driver latency to eliminate acoustic phase cancellation.',
                  style: textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
                ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: AppColors.electricCyan,
                    inactiveTrackColor: Colors.white12,
                    thumbColor: AppColors.electricCyan,
                    overlayColor: AppColors.electricCyan.withValues(alpha: 0.2),
                  ),
                  child: Slider(
                    value: latencyMs.toDouble(),
                    min: -150,
                    max: 150,
                    divisions: 60,
                    onChanged: (val) => SettingsManager.setHardwareAudioLatencyMs(val.round()),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _PresetChip(
                      label: '-50ms (Low Latency)',
                      selected: latencyMs == -50,
                      accent: AppColors.electricCyan,
                      onTap: () => SettingsManager.setHardwareAudioLatencyMs(-50),
                    ),
                    _PresetChip(
                      label: '0ms (Calibrated)',
                      selected: latencyMs == 0,
                      accent: AppColors.electricCyan,
                      onTap: () => SettingsManager.setHardwareAudioLatencyMs(0),
                    ),
                    _PresetChip(
                      label: '+50ms (Buffer Delay)',
                      selected: latencyMs == 50,
                      accent: AppColors.electricCyan,
                      onTap: () => SettingsManager.setHardwareAudioLatencyMs(50),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _PresetChip extends StatelessWidget {
  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  const _PresetChip({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.2) : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? accent : Colors.transparent),
        ),
        child: Text(
          label,
          style: textTheme.labelSmall?.copyWith(
            color: selected ? Colors.white : Colors.white70,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}
