import 'package:flutter/foundation.dart';
import 'device_connect_coordinator.dart';

/// Output route category for Ear Balance gating.
enum RouteCategory {
  headphones,
  speaker,
  remoteCast,
  unknownBluetooth,
}

/// Resolved output route metadata + collision-resistant device key.
class EarBalanceRouteInfo {
  final RouteCategory category;
  final String deviceKey;
  final String displayName;
  final bool isAutoRecognized;

  const EarBalanceRouteInfo({
    required this.category,
    required this.deviceKey,
    required this.displayName,
    required this.isAutoRecognized,
  });

  bool get isHeadphones => category == RouteCategory.headphones;
  bool get isUnknownBluetooth => category == RouteCategory.unknownBluetooth;
}

/// Classifies the active [ConnectedDevice] into a [RouteCategory] and stable [deviceKey].
class EarBalanceRouteResolver {
  static const List<String> _strongEarbudKeywords = <String>[
    'airpods',
    'buds',
    'earbuds',
    'earphones',
    'pods',
    'freebuds',
    'galaxy buds',
    'nothing ear',
    'oneplus buds',
    'pixel buds',
  ];

  static final RegExp _nonAlnum = RegExp(r'[^a-z0-9]+');

  static String _sanitize(String raw) {
    final cleaned = raw.toLowerCase().replaceAll(_nonAlnum, '_').replaceAll(RegExp(r'^_+|_+$'), '');
    return cleaned.isEmpty ? 'device' : cleaned;
  }

  static String _shortHash(String input) {
    int hash = 0x811c9dc5;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0').substring(0, 6);
  }

  static String buildDeviceKey(ConnectedDevice device, {required String prefix}) {
    final cleanName = _sanitize(device.name);
    final rawId = device.id.trim();
    if (rawId.isNotEmpty && rawId != device.name && rawId != 'local_phone') {
      return '$prefix:$cleanName:${_shortHash(rawId)}';
    }
    return '$prefix:$cleanName';
  }

  static bool matchesStrongEarbudName(String name) {
    final lower = name.toLowerCase();
    for (final kw in _strongEarbudKeywords) {
      if (lower.contains(kw)) return true;
    }
    return false;
  }

  static EarBalanceRouteInfo resolve(
    ConnectedDevice device, {
    Map<String, bool> bluetoothChoices = const {},
    bool desktopTreatAsHeadphones = false,
  }) {
    if (device.protocol != ConnectionProtocol.local) {
      return EarBalanceRouteInfo(
        category: RouteCategory.remoteCast,
        deviceKey: buildDeviceKey(device, prefix: 'cast'),
        displayName: device.name,
        isAutoRecognized: true,
      );
    }

    final statusLower = device.status.toLowerCase();

    // Wired / USB headphones auto-enable
    if (statusLower.contains('wired')) {
      return EarBalanceRouteInfo(
        category: RouteCategory.headphones,
        deviceKey: buildDeviceKey(device, prefix: 'wired'),
        displayName: device.name,
        isAutoRecognized: true,
      );
    }

    // Bluetooth A2DP/SCO: check persisted user decision, then strong earbud keywords
    if (statusLower.contains('bluetooth')) {
      final key = buildDeviceKey(device, prefix: 'bt');
      if (bluetoothChoices.containsKey(key)) {
        final isHp = bluetoothChoices[key]!;
        return EarBalanceRouteInfo(
          category: isHp ? RouteCategory.headphones : RouteCategory.speaker,
          deviceKey: key,
          displayName: device.name,
          isAutoRecognized: false,
        );
      }
      if (matchesStrongEarbudName(device.name)) {
        return EarBalanceRouteInfo(
          category: RouteCategory.headphones,
          deviceKey: key,
          displayName: device.name,
          isAutoRecognized: true,
        );
      }
      return EarBalanceRouteInfo(
        category: RouteCategory.unknownBluetooth,
        deviceKey: key,
        displayName: device.name,
        isAutoRecognized: false,
      );
    }

    // Desktop manual headphone override (Windows/Linux lack audio_session endpoint detection)
    final isDesktop = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux ||
            defaultTargetPlatform == TargetPlatform.macOS);
    if (isDesktop && desktopTreatAsHeadphones) {
      return const EarBalanceRouteInfo(
        category: RouteCategory.headphones,
        deviceKey: 'desktop:headphones',
        displayName: 'Desktop Output (Headphones)',
        isAutoRecognized: false,
      );
    }

    return EarBalanceRouteInfo(
      category: RouteCategory.speaker,
      deviceKey: 'local:speaker',
      displayName: device.name,
      isAutoRecognized: true,
    );
  }
}
