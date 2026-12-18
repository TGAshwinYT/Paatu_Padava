import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../services/audio/ear_balance_controller.dart';
import '../../../services/audio/ear_balance_route_resolver.dart';
import '../../../services/storage/settings_manager.dart';
import 'ear_balance_calibration_dialog.dart';

/// Headphone-scoped, per-device L/R Ear Balance control card (-24.0 to +24.0 dB).
/// Attenuates the louder ear so users with uneven earbuds can listen comfortably
/// without digital clipping, and auto-pauses on phone/TV speakers.
class StereoBalanceCard extends StatelessWidget {
  const StereoBalanceCard({super.key});

  static String formatBalanceLabel(double balanceDb, {double makeupDb = 0.0}) {
    if (balanceDb.abs() < 0.25 && makeupDb < 0.25) return 'Balanced (0.0 dB)';
    final (leftDb, rightDb) = EarBalanceController.computeDisplayPerEarDb(balanceDb, makeupDb);
    final dir = balanceDb.abs() < 0.25
        ? 'Center'
        : (balanceDb > 0 ? 'R +${balanceDb.toStringAsFixed(1)} dB' : 'L +${balanceDb.abs().toStringAsFixed(1)} dB');
    return '$dir (L ${leftDb.toStringAsFixed(1)} dB • R ${rightDb >= 0 ? '+' : ''}${rightDb.toStringAsFixed(1)} dB)';
  }

  Future<void> _onSliderChanged(
    BuildContext context,
    EarBalanceRouteInfo route,
    double rawVal,
    double prevVal,
  ) async {
    final stepped = (rawVal * 2).round() / 2.0; // 0.5 dB steps
    final snapped = stepped.abs() < 0.5 ? 0.0 : stepped;
    if (snapped == 0.0 && prevVal != 0.0) {
      HapticFeedback.selectionClick();
    }

    final isConfirmed = SettingsManager.highBalanceConfirmedByDevice[route.deviceKey] == true;
    if (snapped.abs() > EarBalanceController.safeLimitDb && !isConfirmed) {
      final safeClamped = snapped.sign * EarBalanceController.safeLimitDb;
      await SettingsManager.setHeadphoneBalanceDb(route.deviceKey, safeClamped);
      if (!context.mounted) return;
      final accepted = await _showSafetyWarningDialog(context, snapped);
      if (accepted == true) {
        await SettingsManager.setHighBalanceConfirmed(route.deviceKey, true);
        await SettingsManager.setHeadphoneBalanceDb(route.deviceKey, snapped);
      }
      return;
    }

    await SettingsManager.setHeadphoneBalanceDb(route.deviceKey, snapped);
  }

  Future<bool?> _showSafetyWarningDialog(BuildContext context, double requestedDb) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A152B),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Color(0xFFF59E0B)),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'High Ear Balance Warning',
                style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Text(
          'Setting Ear Balance to ${requestedDb.abs().toStringAsFixed(1)} dB (> 12 dB) can cause ear fatigue or hearing damage if you raise master volume. Continue anyway?',
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep Safe (±12 dB)', style: TextStyle(color: Color(0xFF94A3B8))),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFF59E0B)),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('I Understand, Continue', style: TextStyle(color: Colors.black)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final isIos = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    final isDesktop = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux ||
            defaultTargetPlatform == TargetPlatform.macOS);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1A152B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: ValueListenableBuilder<EarBalanceRouteInfo>(
        valueListenable: EarBalanceController.instance.activeRouteNotifier,
        builder: (context, route, _) {
          return ValueListenableBuilder<Map<String, double>>(
            valueListenable: SettingsManager.headphoneBalanceDbByDeviceNotifier,
            builder: (context, byDevice, _) {
              return ValueListenableBuilder<bool>(
                valueListenable: SettingsManager.headphoneOnlyBalanceNotifier,
                builder: (context, headphoneOnly, _) {
                  final isActiveRoute = !headphoneOnly || route.isHeadphones;
                  final deviceDb = byDevice[route.deviceKey] ?? 0.0;
                  final isHighWarning = deviceDb.abs() > EarBalanceController.safeLimitDb;

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Ear Balance (Headphones)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (isHighWarning && isActiveRoute)
                            const Padding(
                              padding: EdgeInsets.only(right: 6),
                              child: Icon(Icons.warning_amber_rounded, color: Color(0xFFF59E0B), size: 18),
                            ),
                          if (deviceDb.abs() >= 0.5)
                            TextButton(
                              onPressed: () => SettingsManager.setHeadphoneBalanceDb(route.deviceKey, 0.0),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: const Text(
                                'Reset',
                                style: TextStyle(
                                  color: Color(0xFF818CF8),
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: isActiveRoute
                              ? const Color(0xFF06B6D4).withValues(alpha: 0.12)
                              : Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              isActiveRoute ? Icons.headphones_rounded : Icons.speaker_rounded,
                              size: 15,
                              color: isActiveRoute ? const Color(0xFF06B6D4) : Colors.white54,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                isActiveRoute
                                    ? '${route.displayName} • ${formatBalanceLabel(deviceDb, makeupDb: SettingsManager.makeupGainDb)}'
                                    : 'Balance paused • ${route.displayName}',
                                style: TextStyle(
                                  color: isActiveRoute ? Colors.white : Colors.white60,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (route.isUnknownBluetooth) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF6366F1).withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Is "${route.displayName}" a headphone? Apply Ear Balance?',
                                  style: const TextStyle(color: Colors.white, fontSize: 11.5),
                                ),
                              ),
                              TextButton(
                                onPressed: () => SettingsManager.setBluetoothHeadphoneChoice(route.deviceKey, true),
                                child: const Text('Yes', style: TextStyle(color: Color(0xFF06B6D4))),
                              ),
                              TextButton(
                                onPressed: () => SettingsManager.setBluetoothHeadphoneChoice(route.deviceKey, false),
                                child: const Text('No', style: TextStyle(color: Colors.white54)),
                              ),
                            ],
                          ),
                        ),
                      ],
                      ValueListenableBuilder<double?>(
                        valueListenable: SettingsManager.pendingLegacyBalanceDbNotifier,
                        builder: (context, pendingDb, _) {
                          if (pendingDb == null || !route.isHeadphones) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF59E0B).withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'Apply your previous balance (${pendingDb >= 0 ? '+' : ''}${pendingDb.toStringAsFixed(1)} dB) to "${route.displayName}"?',
                                      style: const TextStyle(color: Colors.white, fontSize: 11.5),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () => SettingsManager.resolvePendingLegacyBalance(
                                      assignToDeviceKey: route.deviceKey,
                                    ),
                                    child: const Text('Apply', style: TextStyle(color: Color(0xFFF59E0B))),
                                  ),
                                  TextButton(
                                    onPressed: () => SettingsManager.resolvePendingLegacyBalance(),
                                    child: const Text('Dismiss', style: TextStyle(color: Colors.white54)),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Text('L', style: TextStyle(color: Color(0xFF06B6D4), fontWeight: FontWeight.bold, fontSize: 13)),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                activeTrackColor: isHighWarning ? const Color(0xFFF59E0B) : const Color(0xFFA855F7),
                                inactiveTrackColor: Colors.white12,
                                thumbColor: isHighWarning ? const Color(0xFFF59E0B) : const Color(0xFF06B6D4),
                              ),
                              child: Slider(
                                value: deviceDb.clamp(-24.0, 24.0),
                                min: -24.0,
                                max: 24.0,
                                divisions: 96,
                                onChanged: (isAndroid && isActiveRoute)
                                    ? (val) => _onSliderChanged(context, route, val, deviceDb)
                                    : null,
                              ),
                            ),
                          ),
                          const Text('R', style: TextStyle(color: Color(0xFF06B6D4), fontWeight: FontWeight.bold, fontSize: 13)),
                        ],
                      ),
                      if (isDesktop)
                        ValueListenableBuilder<bool>(
                          valueListenable: SettingsManager.desktopTreatOutputAsHeadphonesNotifier,
                          builder: (context, treatHp, _) {
                            return Row(
                              children: [
                                const Expanded(
                                  child: Text('Treat desktop output as headphones',
                                      style: TextStyle(color: Colors.white70, fontSize: 12)),
                                ),
                                Switch.adaptive(
                                  value: treatHp,
                                  onChanged: SettingsManager.setDesktopTreatOutputAsHeadphones,
                                ),
                              ],
                            );
                          },
                        ),
                      if (isIos)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 6),
                          child: Text(
                            'iOS Tip: Open iPhone Settings → Accessibility → Audio/Visual → Balance, or keep it centered if using in-app balance.',
                            style: TextStyle(color: Colors.white60, fontSize: 11),
                          ),
                        ),
                      if (route.isHeadphones && (isAndroid || isIos))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.hearing_rounded, size: 16),
                              label: const Text('Calibrate by Ear (L / R Tone)'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(color: Colors.white24),
                              ),
                              onPressed: () {
                                showDialog<void>(
                                  context: context,
                                  builder: (ctx) => EarBalanceCalibrationDialog(
                                    initialBalanceDb: deviceDb,
                                    makeupDb: SettingsManager.makeupGainDb,
                                    onBalanceChanged: (val) => _onSliderChanged(
                                      ctx,
                                      route,
                                      val,
                                      deviceDb,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ValueListenableBuilder<bool>(
                        valueListenable: SettingsManager.monoAudioEnabledNotifier,
                        builder: (context, mono, _) {
                          return Row(
                            children: [
                              const Expanded(
                                child: Text('Mono Audio (combine L + R)',
                                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                              ),
                              Switch.adaptive(
                                value: mono,
                                onChanged: (isAndroid || isIos)
                                    ? SettingsManager.setMonoAudioEnabled
                                    : null,
                              ),
                            ],
                          );
                        },
                      ),
                      const Text(
                        'Lowers the louder ear to match the weaker ear (prevents clipping). Keep your System Accessibility Balance centered (0) so it does not stack.',
                        style: TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                    ],
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}
