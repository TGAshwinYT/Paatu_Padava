part of 'settings_manager.dart';

List<double> _normalizeTo10Bands(List<double> raw) {
  if (raw.length == 10) return raw;
  if (raw.isEmpty) return List<double>.filled(10, 0.0);
  if (raw.length == 5) {
    // Migrate legacy 5-band curve logarithmically onto 10 ISO bands.
    return EqualizerService.interpolateBands(raw, 10);
  }
  return List<double>.generate(10, (i) => i < raw.length ? raw[i] : 0.0);
}

void _initEqFromBoxImpl(Box box) {
  SettingsManager.eqPresetNotifier.value = box.get('eq_preset', defaultValue: 'flat') as String;

  final rawBands = box.get('eq_bands');
  if (rawBands is List) {
    final parsed = rawBands.map((e) => (e as num).toDouble().clamp(-10.0, 10.0)).toList();
    SettingsManager.eqBandsNotifier.value = _normalizeTo10Bands(parsed);
  } else {
    SettingsManager.eqBandsNotifier.value = List<double>.from(SettingsManager.presets['flat']!);
  }

  SettingsManager.bassBoostNotifier.value =
      (box.get('bass_boost_strength', defaultValue: 0.0) as num).toDouble().clamp(0.0, 1.0);
  SettingsManager.virtualizerNotifier.value =
      (box.get('virtualizer_strength', defaultValue: 0.0) as num).toDouble().clamp(0.0, 1.0);

  final rawCustomPresets = box.get('custom_eq_presets');
  if (rawCustomPresets is Map) {
    final parsed = <String, List<double>>{};
    rawCustomPresets.forEach((k, v) {
      if (v is List) {
        parsed[k.toString()] = v.map((e) => (e as num).toDouble().clamp(-10.0, 10.0)).toList();
      }
    });
    SettingsManager.customEqPresetsNotifier.value = parsed;
  }

  SettingsManager.stereoBalanceNotifier.value =
      ((box.get('stereo_balance', defaultValue: 0.0) as num).toDouble()).clamp(-1.0, 1.0);

  SettingsManager.headphoneOnlyBalanceNotifier.value =
      box.get('ear_balance_headphone_only', defaultValue: true) as bool;
  SettingsManager.monoAudioEnabledNotifier.value =
      box.get('ear_balance_mono_enabled', defaultValue: false) as bool;
  SettingsManager.makeupGainDbNotifier.value =
      ((box.get('ear_balance_makeup_db', defaultValue: 0.0) as num).toDouble()).clamp(0.0, 3.0);
  SettingsManager.desktopTreatOutputAsHeadphonesNotifier.value =
      box.get('ear_balance_desktop_headphones', defaultValue: false) as bool;

  final rawBalances = box.get('ear_balance_by_device');
  final parsedBalances = <String, double>{};
  if (rawBalances is Map) {
    rawBalances.forEach((k, v) {
      if (v is num) parsedBalances[k.toString()] = v.toDouble().clamp(-24.0, 24.0);
    });
  }
  SettingsManager.headphoneBalanceDbByDeviceNotifier.value = parsedBalances;

  final rawBtChoices = box.get('ear_balance_bt_choices');
  final parsedBt = <String, bool>{};
  if (rawBtChoices is Map) {
    rawBtChoices.forEach((k, v) {
      if (v is bool) parsedBt[k.toString()] = v;
    });
  }
  SettingsManager.bluetoothHeadphoneChoicesNotifier.value = parsedBt;

  final rawHighConf = box.get('ear_balance_high_confirmed');
  final parsedHigh = <String, bool>{};
  if (rawHighConf is Map) {
    rawHighConf.forEach((k, v) {
      if (v is bool) parsedHigh[k.toString()] = v;
    });
  }
  SettingsManager.highBalanceConfirmedByDeviceNotifier.value = parsedHigh;

  // Legacy migration prompt: AudioDspBridge.kt applied balance * 60.0 dB (positive = favor Right).
  final legacyMigrated = box.get('ear_balance_legacy_migrated', defaultValue: false) as bool;
  final savedPending = box.get('ear_balance_pending_legacy_db');
  if (savedPending is num) {
    SettingsManager.pendingLegacyBalanceDbNotifier.value =
        savedPending.toDouble().clamp(-24.0, 24.0);
  } else if (!legacyMigrated && SettingsManager.stereoBalanceNotifier.value.abs() >= 0.02) {
    final migratedDb = (SettingsManager.stereoBalanceNotifier.value * 60.0).clamp(-24.0, 24.0);
    SettingsManager.pendingLegacyBalanceDbNotifier.value = migratedDb;
    box.put('ear_balance_pending_legacy_db', migratedDb);
    box.put('ear_balance_legacy_migrated', true);
  } else {
    SettingsManager.pendingLegacyBalanceDbNotifier.value = null;
  }
}

Future<void> _setStereoBalanceImpl(double balance) async {
  final clamped = balance.clamp(-1.0, 1.0);
  SettingsManager.stereoBalanceNotifier.value = clamped;
  await SettingsManager._box.put('stereo_balance', clamped);
}

Future<void> _setHeadphoneOnlyBalanceImpl(bool enabled) async {
  SettingsManager.headphoneOnlyBalanceNotifier.value = enabled;
  await SettingsManager._box.put('ear_balance_headphone_only', enabled);
}

Future<void> _setHeadphoneBalanceDbImpl(String deviceKey, double balanceDb) async {
  final clamped = balanceDb.clamp(-24.0, 24.0);
  final updated = Map<String, double>.from(SettingsManager.headphoneBalanceDbByDeviceNotifier.value);
  updated[deviceKey] = clamped;
  SettingsManager.headphoneBalanceDbByDeviceNotifier.value = updated;
  await SettingsManager._box.put('ear_balance_by_device', updated);
}

Future<void> _removeHeadphoneBalanceProfileImpl(String deviceKey) async {
  final updated = Map<String, double>.from(SettingsManager.headphoneBalanceDbByDeviceNotifier.value);
  updated.remove(deviceKey);
  SettingsManager.headphoneBalanceDbByDeviceNotifier.value = updated;
  await SettingsManager._box.put('ear_balance_by_device', updated);
}

Future<void> _setBluetoothHeadphoneChoiceImpl(String deviceKey, bool isHeadphone) async {
  final updated = Map<String, bool>.from(SettingsManager.bluetoothHeadphoneChoicesNotifier.value);
  updated[deviceKey] = isHeadphone;
  SettingsManager.bluetoothHeadphoneChoicesNotifier.value = updated;
  await SettingsManager._box.put('ear_balance_bt_choices', updated);
}

Future<void> _setHighBalanceConfirmedImpl(String deviceKey, bool confirmed) async {
  final updated = Map<String, bool>.from(SettingsManager.highBalanceConfirmedByDeviceNotifier.value);
  updated[deviceKey] = confirmed;
  SettingsManager.highBalanceConfirmedByDeviceNotifier.value = updated;
  await SettingsManager._box.put('ear_balance_high_confirmed', updated);
}

Future<void> _setMonoAudioEnabledImpl(bool enabled) async {
  SettingsManager.monoAudioEnabledNotifier.value = enabled;
  await SettingsManager._box.put('ear_balance_mono_enabled', enabled);
}

Future<void> _setMakeupGainDbImpl(double makeupDb) async {
  final clamped = makeupDb.clamp(0.0, 3.0);
  SettingsManager.makeupGainDbNotifier.value = clamped;
  await SettingsManager._box.put('ear_balance_makeup_db', clamped);
}

Future<void> _resolvePendingLegacyBalanceImpl({String? assignToDeviceKey}) async {
  final pending = SettingsManager.pendingLegacyBalanceDbNotifier.value;
  if (assignToDeviceKey != null && pending != null) {
    await _setHeadphoneBalanceDbImpl(assignToDeviceKey, pending);
  }
  SettingsManager.pendingLegacyBalanceDbNotifier.value = null;
  await SettingsManager._box.delete('ear_balance_pending_legacy_db');
  await SettingsManager._box.put('ear_balance_legacy_migrated', true);
}

Future<void> _setDesktopTreatOutputAsHeadphonesImpl(bool enabled) async {
  SettingsManager.desktopTreatOutputAsHeadphonesNotifier.value = enabled;
  await SettingsManager._box.put('ear_balance_desktop_headphones', enabled);
}

Future<void> _setEqPresetImpl(String presetKey) async {
  if (SettingsManager.presets.containsKey(presetKey)) {
    SettingsManager.eqPresetNotifier.value = presetKey;
    SettingsManager.eqBandsNotifier.value = List<double>.from(SettingsManager.presets[presetKey]!);
    await SettingsManager._box.put('eq_preset', presetKey);
    await SettingsManager._box.put('eq_bands', SettingsManager.eqBandsNotifier.value);
  } else if (presetKey.startsWith('custom_')) {
    final name = presetKey.substring(7);
    await _applyCustomEqPresetImpl(name);
  }
}

Future<void> _setEqBandImpl(int index, double gain) async {
  if (index >= 0 && index < SettingsManager.eqBandsNotifier.value.length) {
    final updated = List<double>.from(SettingsManager.eqBandsNotifier.value);
    updated[index] = gain.clamp(-10.0, 10.0);
    SettingsManager.eqBandsNotifier.value = updated;
    SettingsManager.eqPresetNotifier.value = 'custom';
    await SettingsManager._box.put('eq_preset', 'custom');
    await SettingsManager._box.put('eq_bands', updated);
  }
}

Future<void> _setBassBoostImpl(double value) async {
  final clamped = value.clamp(0.0, 1.0);
  SettingsManager.bassBoostNotifier.value = clamped;
  await SettingsManager._box.put('bass_boost_strength', clamped);
}

Future<void> _setVirtualizerImpl(double value) async {
  final clamped = value.clamp(0.0, 1.0);
  SettingsManager.virtualizerNotifier.value = clamped;
  await SettingsManager._box.put('virtualizer_strength', clamped);
}

Future<void> _applyCustomEqPresetImpl(String name) async {
  final currentCustom = SettingsManager.customEqPresetsNotifier.value;
  if (currentCustom.containsKey(name)) {
    final bands = _normalizeTo10Bands(List<double>.from(currentCustom[name]!));
    SettingsManager.eqPresetNotifier.value = 'custom_$name';
    SettingsManager.eqBandsNotifier.value = bands;
    await SettingsManager._box.put('eq_preset', 'custom_$name');
    await SettingsManager._box.put('eq_bands', bands);
  }
}

Future<void> _saveCustomEqPresetImpl(String name, List<double> bands) async {
  final updated = Map<String, List<double>>.from(SettingsManager.customEqPresetsNotifier.value);
  updated[name] = List<double>.from(bands);
  SettingsManager.customEqPresetsNotifier.value = updated;
  await SettingsManager._box.put('custom_eq_presets', updated);
  await _applyCustomEqPresetImpl(name);
}

Future<void> _deleteCustomEqPresetImpl(String name) async {
  final updated = Map<String, List<double>>.from(SettingsManager.customEqPresetsNotifier.value);
  updated.remove(name);
  SettingsManager.customEqPresetsNotifier.value = updated;
  await SettingsManager._box.put('custom_eq_presets', updated);
  if (SettingsManager.eqPresetNotifier.value == 'custom_$name') {
    await _setEqPresetImpl('flat');
  }
}
