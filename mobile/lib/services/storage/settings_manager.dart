import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../auth/auth_manager.dart';
import '../audio/equalizer_service.dart';
import '../network/connectivity_service.dart';
import '../platform/battery_optimization_service.dart';

part 'settings_manager_eq_ext.dart';

enum NextTrackStrategyMode {
  unifiedSmartRadio,
  spotifyStyle,
  ytMusicStyle,
  markovCosineRadio,
}

enum DesktopLayoutPreference {
  auto,
  compact,
  expanded,
}

class SettingsManager {
  static const String boxName = 'settings_box';

  static final ValueNotifier<String> streamingQualityNotifier = ValueNotifier<String>('320kbps');
  static final ValueNotifier<String> downloadQualityNotifier = ValueNotifier<String>('320kbps');
  static final ValueNotifier<bool> volumeNormalizationNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> autoplayNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<int> crossfadeDurationNotifier = ValueNotifier<int>(0);
  static final ValueNotifier<bool> dualPlayerCrossfadeNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> beatMatchedTransitionsNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<int> transitionPhraseBeatsNotifier = ValueNotifier<int>(8);
  static final ValueNotifier<String> eqPresetNotifier = ValueNotifier<String>('flat');
  static final ValueNotifier<List<double>> eqBandsNotifier =
      ValueNotifier<List<double>>([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]);
  static final ValueNotifier<double> bassBoostNotifier = ValueNotifier<double>(0.0);
  static final ValueNotifier<double> virtualizerNotifier = ValueNotifier<double>(0.0);
  static final ValueNotifier<double> stereoBalanceNotifier = ValueNotifier<double>(0.0);
  static final headphoneOnlyBalanceNotifier = ValueNotifier<bool>(true);
  static final headphoneBalanceDbByDeviceNotifier = ValueNotifier<Map<String, double>>({});
  static final bluetoothHeadphoneChoicesNotifier = ValueNotifier<Map<String, bool>>({});
  static final highBalanceConfirmedByDeviceNotifier = ValueNotifier<Map<String, bool>>({});
  static final monoAudioEnabledNotifier = ValueNotifier<bool>(false);
  static final makeupGainDbNotifier = ValueNotifier<double>(0.0);
  static final pendingLegacyBalanceDbNotifier = ValueNotifier<double?>(null);
  static final desktopTreatOutputAsHeadphonesNotifier = ValueNotifier<bool>(false);
  static final ValueNotifier<Map<String, List<double>>> customEqPresetsNotifier =
      ValueNotifier<Map<String, List<double>>>({});
  static final ValueNotifier<List<String>> languagesNotifier = ValueNotifier<List<String>>(['Tamil', 'English']);
  static final ValueNotifier<NextTrackStrategyMode> nextTrackStrategyNotifier =
      ValueNotifier<NextTrackStrategyMode>(NextTrackStrategyMode.unifiedSmartRadio);
  static final ValueNotifier<int> maxCacheSizeMbNotifier = ValueNotifier<int>(500);
  static final ValueNotifier<int> bluetoothDelayMsNotifier = ValueNotifier<int>(0);
  static final ValueNotifier<int> hardwareAudioLatencyMsNotifier = ValueNotifier<int>(0);
  static final ValueNotifier<String> lyricsPreferredLanguageNotifier = ValueNotifier<String>('default');
  static final ValueNotifier<bool> playerGesturesEnabledNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<String> themeModeNotifier = ValueNotifier<String>('amoled');
  static final ValueNotifier<bool> dynamicBackgroundNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> indicRomanizationNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> keepScreenAwakeNotifier = ValueNotifier<bool>(false);
  static final ValueNotifier<bool> downloadWifiOnlyNotifier = ValueNotifier<bool>(false);
  static final ValueNotifier<bool> smartCacheWifiOnlyNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<String> downloadPathNotifier = ValueNotifier<String>('Internal Storage');
  static final ValueNotifier<String> homeHeroBannerModeNotifier = ValueNotifier<String>('smart');
  static final ValueNotifier<String> homeTop10ChartLayoutNotifier = ValueNotifier<String>('vertical');
  static final ValueNotifier<bool> homeRememberFeelingNotifier = ValueNotifier<bool>(false);
  static final ValueNotifier<bool> homeShowQuickPicksNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> persistentBackgroundPlaybackNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> smartDownloadsEnabledNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<int> smartDownloadsCapNotifier = ValueNotifier<int>(50);
  static final ValueNotifier<bool> sameLanguageLockNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<String> preferredTunerModeNotifier = ValueNotifier<String>('mix');
  static final ValueNotifier<DesktopLayoutPreference> desktopLayoutPreferenceNotifier =
      ValueNotifier<DesktopLayoutPreference>(DesktopLayoutPreference.auto);

  static String get streamingQuality => streamingQualityNotifier.value;
  /// Returns the resolved bitrate string ('320kbps', '160kbps', '96kbps').
  /// If user selected 'auto', dynamically queries ConnectivityService for the optimal bitrate.
  static String get effectiveStreamingQuality {
    final q = streamingQualityNotifier.value;
    if (q == 'auto') {
      return ConnectivityService.recommendedStreamingQuality;
    }
    return q;
  }
  static String get downloadQuality => downloadQualityNotifier.value;
  static bool get isVolumeNormalizationEnabled => volumeNormalizationNotifier.value;
  static bool get isAutoplayEnabled => autoplayNotifier.value;
  static int get crossfadeSeconds => crossfadeDurationNotifier.value;
  static bool get isDualPlayerCrossfadeEnabled => dualPlayerCrossfadeNotifier.value;
  static bool get isBeatMatchEnabled => beatMatchedTransitionsNotifier.value;
  static int get transitionPhraseBeats => transitionPhraseBeatsNotifier.value;
  static String get eqPreset => eqPresetNotifier.value;
  static List<double> get eqBands => eqBandsNotifier.value;
  static double get bassBoost => bassBoostNotifier.value;
  static double get virtualizer => virtualizerNotifier.value;
  static double get stereoBalance => stereoBalanceNotifier.value;
  static bool get isHeadphoneOnlyBalanceEnabled => headphoneOnlyBalanceNotifier.value;
  static Map<String, double> get headphoneBalanceDbByDevice => headphoneBalanceDbByDeviceNotifier.value;
  static Map<String, bool> get bluetoothHeadphoneChoices => bluetoothHeadphoneChoicesNotifier.value;
  static Map<String, bool> get highBalanceConfirmedByDevice => highBalanceConfirmedByDeviceNotifier.value;
  static bool get isMonoAudioEnabled => monoAudioEnabledNotifier.value;
  static double get makeupGainDb => makeupGainDbNotifier.value;
  static double? get pendingLegacyBalanceDb => pendingLegacyBalanceDbNotifier.value;
  static bool get desktopTreatOutputAsHeadphones => desktopTreatOutputAsHeadphonesNotifier.value;
  static Map<String, List<double>> get customEqPresets => customEqPresetsNotifier.value;
  static NextTrackStrategyMode get nextTrackStrategy => nextTrackStrategyNotifier.value;
  static int get maxCacheSizeMb => maxCacheSizeMbNotifier.value;
  static int get bluetoothDelayMs => bluetoothDelayMsNotifier.value;
  static int get hardwareAudioLatencyMs => hardwareAudioLatencyMsNotifier.value;
  static String get lyricsPreferredLanguage => lyricsPreferredLanguageNotifier.value;
  static bool get isPlayerGesturesEnabled => playerGesturesEnabledNotifier.value;
  static String get themeMode => themeModeNotifier.value;
  static bool get isDynamicBackgroundEnabled => dynamicBackgroundNotifier.value;
  static bool get isIndicRomanizationEnabled => indicRomanizationNotifier.value;
  static bool get isKeepScreenAwakeEnabled => keepScreenAwakeNotifier.value;
  static bool get isDownloadWifiOnlyEnabled => downloadWifiOnlyNotifier.value;
  static String get downloadPath => downloadPathNotifier.value;
  static String get homeHeroBannerMode => homeHeroBannerModeNotifier.value;
  static String get homeTop10ChartLayout => homeTop10ChartLayoutNotifier.value;
  static bool get isHomeRememberFeelingEnabled => homeRememberFeelingNotifier.value;
  static bool get isHomeShowQuickPicksEnabled => homeShowQuickPicksNotifier.value;
  static bool get isPersistentBackgroundPlaybackEnabled => persistentBackgroundPlaybackNotifier.value;
  static bool get isSmartDownloadsEnabled => smartDownloadsEnabledNotifier.value;
  static int get smartDownloadsCap => smartDownloadsCapNotifier.value;
  static bool get sameLanguageLock => sameLanguageLockNotifier.value;
  static String get preferredTunerMode => preferredTunerModeNotifier.value;
  static DesktopLayoutPreference get desktopLayoutPreference =>
      desktopLayoutPreferenceNotifier.value;

  /// Single coordinated preferred languages accessor:
  /// Uses AuthManager profile preferences as the source of truth,
  /// seamlessly falling back to local settings if unauthenticated.
  static List<String> get preferredLanguages {
    final userLangs = AuthManager.currentUser?.preferredLanguages;
    if (userLangs != null && userLangs.isNotEmpty) {
      return userLangs;
    }
    return languagesNotifier.value;
  }

  static Box get _box => Hive.box(boxName);

  static final Map<String, List<double>> presets = {
    'flat': [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
    'bass_boost': [6.0, 5.5, 4.0, 1.5, -1.0, 0.0, 0.5, 1.0, 1.0, 0.5],
    'bass_treble': [5.5, 4.5, 2.5, 0.0, -1.5, -1.0, 1.5, 3.5, 4.5, 5.5],
    '3d_concert': [3.5, 2.5, 1.5, -1.0, -0.5, 1.0, -1.0, 2.5, 4.5, 5.5],
    'tamil_melody': [2.5, 2.0, 1.0, 0.5, 1.5, 3.0, 2.5, 1.5, 2.0, 2.5],
    'acoustic': [3.5, 3.0, 2.5, 1.5, 1.0, 1.5, 2.0, 2.5, 2.5, 2.0],
    'electronic': [5.0, 4.5, 3.0, 1.0, -0.5, 0.0, 1.5, 2.5, 3.5, 4.5],
    'rock': [4.5, 3.5, 2.5, 0.5, -1.5, -0.5, 1.5, 3.0, 4.0, 4.5],
    'pop': [-1.0, 0.5, 2.0, 3.0, 4.0, 3.5, 2.5, 1.5, 0.0, -1.0],
    'classical': [4.0, 3.5, 2.5, 1.5, 0.0, 0.0, 1.5, 2.5, 3.5, 4.0],
    'hip_hop': [5.5, 5.0, 3.5, 1.5, 0.0, 0.5, 1.5, 2.5, 3.0, 3.5],
    'vocal_booster': [-2.0, -1.0, 1.5, 3.0, 4.5, 5.5, 4.5, 3.0, 1.5, 0.5],
    'deep': [5.5, 5.0, 3.5, 2.0, 0.5, 0.0, -1.0, -1.5, -2.0, -2.0],
  };

  static Future<void> init() async {
    await Hive.openBox(boxName);

    streamingQualityNotifier.value = _box.get('streaming_quality', defaultValue: '320kbps') as String;
    downloadQualityNotifier.value = _box.get('download_quality', defaultValue: '320kbps') as String;
    volumeNormalizationNotifier.value = _box.get('volume_normalization', defaultValue: true) as bool;
    autoplayNotifier.value = _box.get('autoplay', defaultValue: true) as bool;
    crossfadeDurationNotifier.value = (_box.get('crossfade_seconds', defaultValue: 0) as num).toInt().clamp(0, 12);
    dualPlayerCrossfadeNotifier.value = _box.get('dual_player_crossfade_enabled', defaultValue: true) as bool;
    beatMatchedTransitionsNotifier.value = _box.get('beat_match_transitions_enabled', defaultValue: true) as bool;
    transitionPhraseBeatsNotifier.value = (_box.get('transition_phrase_beats', defaultValue: 8) as num).toInt();
    _initEqFromBoxImpl(_box);

    final rawLangs = _box.get('languages');
    if (rawLangs is List) {
      languagesNotifier.value = rawLangs.map((e) => e.toString()).toList();
    }

    final savedStrategyStr = _box.get('next_track_strategy', defaultValue: 'unifiedSmartRadio') as String;
    nextTrackStrategyNotifier.value = NextTrackStrategyMode.values.firstWhere(
      (m) => m.name == savedStrategyStr,
      orElse: () => NextTrackStrategyMode.unifiedSmartRadio,
    );
    maxCacheSizeMbNotifier.value = (_box.get('max_cache_size_mb', defaultValue: 500) as num).toInt();
    bluetoothDelayMsNotifier.value = (_box.get('bluetooth_delay_ms', defaultValue: 0) as num).toInt().clamp(-500, 500);
    hardwareAudioLatencyMsNotifier.value = (_box.get('hardware_audio_latency_ms', defaultValue: 0) as num).toInt().clamp(-150, 150);
    lyricsPreferredLanguageNotifier.value = _box.get('lyrics_preferred_language', defaultValue: 'default') as String;
    playerGesturesEnabledNotifier.value = _box.get('player_gestures_enabled', defaultValue: true) as bool;
    themeModeNotifier.value = _box.get('theme_mode', defaultValue: 'amoled') as String;
    dynamicBackgroundNotifier.value = _box.get('dynamic_background', defaultValue: true) as bool;
    indicRomanizationNotifier.value = _box.get('indic_romanization', defaultValue: true) as bool;
    keepScreenAwakeNotifier.value = _box.get('keep_screen_awake', defaultValue: false) as bool;
    BatteryOptimizationService.setKeepScreenOn(keepScreenAwakeNotifier.value);
    downloadWifiOnlyNotifier.value = _box.get('download_wifi_only', defaultValue: false) as bool;
    smartCacheWifiOnlyNotifier.value = _box.get('smart_cache_wifi_only', defaultValue: true) as bool;
    downloadPathNotifier.value = _box.get('download_path', defaultValue: 'Internal Storage') as String;
    homeHeroBannerModeNotifier.value = _box.get('home_hero_banner_mode', defaultValue: 'smart') as String;
    homeTop10ChartLayoutNotifier.value = _box.get('home_top10_chart_layout', defaultValue: 'vertical') as String;
    homeRememberFeelingNotifier.value = _box.get('home_remember_feeling', defaultValue: false) as bool;
    homeShowQuickPicksNotifier.value = _box.get('home_show_quick_picks', defaultValue: true) as bool;
    smartDownloadsEnabledNotifier.value = _box.get('smart_downloads_enabled', defaultValue: true) as bool;
    smartDownloadsCapNotifier.value = (_box.get('smart_downloads_cap', defaultValue: 50) as num).toInt();
    persistentBackgroundPlaybackNotifier.value =
        _box.get('persistent_background_playback', defaultValue: false) as bool;
    sameLanguageLockNotifier.value =
        _box.get('same_language_lock', defaultValue: true) as bool;
    preferredTunerModeNotifier.value =
        _box.get('preferred_tuner_mode', defaultValue: 'mix') as String;
    final savedLayoutStr =
        _box.get('desktop_layout_preference', defaultValue: 'auto') as String;
    desktopLayoutPreferenceNotifier.value = DesktopLayoutPreference.values.firstWhere(
      (p) => p.name == savedLayoutStr,
      orElse: () => DesktopLayoutPreference.auto,
    );
  }

  static Future<void> setDesktopLayoutPreference(DesktopLayoutPreference pref) async {
    desktopLayoutPreferenceNotifier.value = pref;
    if (Hive.isBoxOpen(boxName)) {
      await _box.put('desktop_layout_preference', pref.name);
    }
  }

  static Future<void> setSameLanguageLock(bool enabled) async {
    sameLanguageLockNotifier.value = enabled;
    await _box.put('same_language_lock', enabled);
  }

  static Future<void> setPreferredTunerMode(String mode) async {
    preferredTunerModeNotifier.value = mode;
    await _box.put('preferred_tuner_mode', mode);
  }

  static Future<void> setStereoBalance(double balance) => _setStereoBalanceImpl(balance);
  static Future<void> setHeadphoneOnlyBalance(bool v) => _setHeadphoneOnlyBalanceImpl(v);
  static Future<void> setHeadphoneBalanceDb(String k, double db) => _setHeadphoneBalanceDbImpl(k, db);
  static Future<void> removeHeadphoneBalanceProfile(String k) => _removeHeadphoneBalanceProfileImpl(k);
  static Future<void> setBluetoothHeadphoneChoice(String k, bool v) => _setBluetoothHeadphoneChoiceImpl(k, v);
  static Future<void> setHighBalanceConfirmed(String k, bool v) => _setHighBalanceConfirmedImpl(k, v);
  static Future<void> setMonoAudioEnabled(bool v) => _setMonoAudioEnabledImpl(v);
  static Future<void> setMakeupGainDb(double db) => _setMakeupGainDbImpl(db);
  static Future<void> resolvePendingLegacyBalance({String? assignToDeviceKey}) =>
      _resolvePendingLegacyBalanceImpl(assignToDeviceKey: assignToDeviceKey);
  static Future<void> setDesktopTreatOutputAsHeadphones(bool v) => _setDesktopTreatOutputAsHeadphonesImpl(v);

  static Future<void> setPersistentBackgroundPlayback(bool enabled) async {
    persistentBackgroundPlaybackNotifier.value = enabled;
    await _box.put('persistent_background_playback', enabled);
  }

  static Future<void> setSmartDownloadsEnabled(bool enabled) async {
    smartDownloadsEnabledNotifier.value = enabled;
    await _box.put('smart_downloads_enabled', enabled);
  }

  static Future<void> setSmartDownloadsCap(int cap) async {
    smartDownloadsCapNotifier.value = cap;
    await _box.put('smart_downloads_cap', cap);
  }

  static Future<void> setThemeMode(String mode) async {
    themeModeNotifier.value = mode;
    await _box.put('theme_mode', mode);
  }

  static Future<void> setDynamicBackground(bool enabled) async {
    dynamicBackgroundNotifier.value = enabled;
    await _box.put('dynamic_background', enabled);
  }

  static Future<void> setIndicRomanization(bool enabled) async {
    await setLyricsPreferredLanguage(enabled ? 'english' : 'default');
  }

  static Future<void> setKeepScreenAwake(bool enabled) async {
    keepScreenAwakeNotifier.value = enabled;
    BatteryOptimizationService.setKeepScreenOn(enabled);
    await _box.put('keep_screen_awake', enabled);
  }

  static Future<void> setDownloadWifiOnly(bool enabled) async {
    downloadWifiOnlyNotifier.value = enabled; await _box.put('download_wifi_only', enabled);
  }
  static Future<void> setSmartCacheWifiOnly(bool enabled) async {
    smartCacheWifiOnlyNotifier.value = enabled; await _box.put('smart_cache_wifi_only', enabled);
  }

  static Future<void> setDownloadPath(String path) async {
    downloadPathNotifier.value = path;
    await _box.put('download_path', path);
  }

  static Future<void> setHomeHeroBannerMode(String mode) async {
    homeHeroBannerModeNotifier.value = mode;
    await _box.put('home_hero_banner_mode', mode);
  }

  static Future<void> setHomeTop10ChartLayout(String layout) async {
    homeTop10ChartLayoutNotifier.value = layout;
    await _box.put('home_top10_chart_layout', layout);
  }

  static Future<void> setHomeRememberFeeling(bool enabled) async {
    homeRememberFeelingNotifier.value = enabled;
    await _box.put('home_remember_feeling', enabled);
  }

  static Future<void> setHomeShowQuickPicks(bool enabled) async {
    homeShowQuickPicksNotifier.value = enabled;
    await _box.put('home_show_quick_picks', enabled);
  }

  static Future<void> setLyricsPreferredLanguage(String lang) async {
    final normalized = lang == 'english' ? 'english' : 'default';
    final isEnglish = normalized == 'english';
    lyricsPreferredLanguageNotifier.value = normalized;
    indicRomanizationNotifier.value = isEnglish;
    await _box.put('lyrics_preferred_language', normalized);
    await _box.put('indic_romanization', isEnglish);
  }

  static Future<void> setPlayerGesturesEnabled(bool enabled) async {
    playerGesturesEnabledNotifier.value = enabled;
    await _box.put('player_gestures_enabled', enabled);
  }

  static Future<void> setBluetoothDelayMs(int ms) async {
    final clamped = ms.clamp(-500, 500);
    bluetoothDelayMsNotifier.value = clamped;
    await _box.put('bluetooth_delay_ms', clamped);
  }

  static Future<void> setHardwareAudioLatencyMs(int ms) async {
    final clamped = ms.clamp(-150, 150);
    hardwareAudioLatencyMsNotifier.value = clamped;
    await _box.put('hardware_audio_latency_ms', clamped);
  }

  static Future<void> setMaxCacheSizeMb(int mb) async {
    maxCacheSizeMbNotifier.value = mb;
    await _box.put('max_cache_size_mb', mb);
  }

  static Future<void> setNextTrackStrategy(NextTrackStrategyMode mode) async {
    nextTrackStrategyNotifier.value = mode;
    await _box.put('next_track_strategy', mode.name);
  }

  static Future<void> setStreamingQuality(String quality) async {
    streamingQualityNotifier.value = quality;
    await _box.put('streaming_quality', quality);
  }

  static Future<void> setDownloadQuality(String quality) async {
    downloadQualityNotifier.value = quality;
    await _box.put('download_quality', quality);
  }

  static Future<void> setVolumeNormalization(bool enabled) async {
    volumeNormalizationNotifier.value = enabled; await _box.put('volume_normalization', enabled);
  }
  static Future<void> setAutoplay(bool enabled) async {
    autoplayNotifier.value = enabled; await _box.put('autoplay', enabled);
  }

  static Future<void> setCrossfadeSeconds(int seconds) async {
    final clamped = seconds.clamp(0, 12);
    crossfadeDurationNotifier.value = clamped;
    await _box.put('crossfade_seconds', clamped);
  }

  static Future<void> setDualPlayerCrossfadeEnabled(bool enabled) async {
    dualPlayerCrossfadeNotifier.value = enabled; await _box.put('dual_player_crossfade_enabled', enabled);
  }
  static Future<void> setBeatMatchedTransitions(bool enabled) async {
    beatMatchedTransitionsNotifier.value = enabled; await _box.put('beat_match_transitions_enabled', enabled);
  }

  static Future<void> setTransitionPhraseBeats(int beats) async {
    final clamped = [4, 8, 16].contains(beats) ? beats : 8;
    transitionPhraseBeatsNotifier.value = clamped;
    await _box.put('transition_phrase_beats', clamped);
  }

  static Future<void> setEqPreset(String presetKey) => _setEqPresetImpl(presetKey);
  static Future<void> setEqBand(int index, double gain) => _setEqBandImpl(index, gain);
  static Future<void> setBassBoost(double value) => _setBassBoostImpl(value);
  static Future<void> setVirtualizer(double value) => _setVirtualizerImpl(value);
  static Future<void> applyCustomEqPreset(String name) => _applyCustomEqPresetImpl(name);
  static Future<void> saveCustomEqPreset(String name, List<double> bands) => _saveCustomEqPresetImpl(name, bands);
  static Future<void> deleteCustomEqPreset(String name) => _deleteCustomEqPresetImpl(name);

  static Future<void> setPreferredLanguages(List<String> langs) async {
    languagesNotifier.value = List<String>.from(langs);
    await _box.put('languages', langs);
    // Coordinated sync to AuthManager and Supabase
    await AuthManager.updateLanguagePreferences(langs);
  }
}
