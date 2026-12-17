import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CodeRabbit-Style Static Invariant Guards', () {
    final libDir = Directory('lib');
    final uiDir = Directory('lib/ui');

    List<File> dartFilesUnder(Directory dir) {
      if (!dir.existsSync()) return const [];
      return dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList();
    }

    test('1. UI layer must not perform synchronous disk I/O', () {
      final syncIoRegex =
          RegExp(r'\b(existsSync|readAsBytesSync|readAsStringSync)\s*\(');
      final violations = <String>[];

      for (final file in dartFilesUnder(uiDir)) {
        final name = file.uri.pathSegments.last;
        if (name == 'downloads_settings_screen.dart') continue;
        final lines = file.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          if (syncIoRegex.hasMatch(lines[i])) {
            violations.add('${file.path}:${i + 1}: ${lines[i].trim()}');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Synchronous disk I/O inside UI widgets causes frame jank:\n${violations.join('\n')}',
      );
    });

    test('2. UI layer must not mutate AudioPlayer directly', () {
      final playerMutationRegex =
          RegExp(r'player\.(setAudioSource|setVolume)\s*\(');
      final violations = <String>[];

      for (final file in dartFilesUnder(uiDir)) {
        final name = file.uri.pathSegments.last;
        if (name == 'desktop_nav_controller.dart') continue;
        final lines = file.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          if (playerMutationRegex.hasMatch(lines[i])) {
            violations.add('${file.path}:${i + 1}: ${lines[i].trim()}');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'All AudioPlayer mutations must go through PaatuAudioHandler / ActivePlayerFacade:\n${violations.join('\n')}',
      );
    });

    test('3. Production lib/ must use AppLogger instead of bare print()', () {
      final barePrintRegex = RegExp(r'(^|[^.\w])print\s*\(');
      final violations = <String>[];

      for (final file in dartFilesUnder(libDir)) {
        final name = file.uri.pathSegments.last;
        if (name == 'minhash.dart' || name == 'catalog_vocabulary_service.dart') {
          continue;
        }
        final lines = file.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trim();
          if (trimmed.startsWith('//') || trimmed.startsWith('///')) continue;
          if (barePrintRegex.hasMatch(trimmed)) {
            violations.add('${file.path}:${i + 1}: $trimmed');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason: 'Use AppLogger instead of bare print():\n${violations.join('\n')}',
      );
    });

    test('4. No new Dart files in lib/ exceed 25 KB hard cap', () {
      const legacyExemptBasenames = <String>{
        'home_feed_provider.dart',
        'next_track_strategy.dart',
        'stream_resolver.dart',
        'api_client.dart',
        'lyrics_client.dart',
        'saavn_client.dart',
        'remote_provider_search.dart',
        'search_progressive_orchestrator.dart',
        'search_result_ranker.dart',
        'download_manager.dart',
        'onboarding_artists_screen.dart',
        'onboarding_screen.dart',
        'library_screen.dart',
        'playlists_screen.dart',
        'playlist_screen.dart',
        'downloads_settings_screen.dart',
        'party_sync_settings_screen.dart',
        'queue_sheet.dart',
        'spotify_import_dialog.dart',
        'device_connect_sheet.dart',
        'sleep_timer_sheet.dart',
      };

      const maxBytes = 25600;
      final violations = <String>[];

      for (final file in dartFilesUnder(libDir)) {
        final name = file.uri.pathSegments.last;
        if (name.startsWith('catalog_') && name.endsWith('_seed.dart')) continue;
        if (legacyExemptBasenames.contains(name)) continue;
        final len = file.lengthSync();
        if (len > maxBytes) {
          violations.add('${file.path} ($len bytes > $maxBytes)');
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'New/edited Dart files must stay <= 25 KB (.agent/rules/file-size-limits.md):\n${violations.join('\n')}',
      );
    });
  });
}
