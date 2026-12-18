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

    String stripComments(String source) => source
        .replaceAll(RegExp(r'//.*$', multiLine: true), '')
        .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');

    test('5. Uri.http/Uri.https must not interpolate raw \$vars into path string', () {
      final rawUriPathInterp = RegExp(
        r'''Uri\.https?\(\s*[^,]+,\s*['"][^'"]*\$''',
      );
      final violations = <String>[];

      for (final file in dartFilesUnder(libDir)) {
        final content = stripComments(file.readAsStringSync());
        for (final match in rawUriPathInterp.allMatches(content)) {
          final line = '\n'.allMatches(content.substring(0, match.start)).length + 1;
          violations.add('${file.path}:$line: ${match.group(0)}');
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Use Uri.https(host, path, query) with static path or pathSegments instead of raw \$ interpolation:\n${violations.join('\n')}',
      );
    });

    test('6. Completer.complete must never pass await or its own .future', () {
      final badCompleteRegex = RegExp(
        r'\.complete(?:Error)?\s*\(\s*(?:await\s+|[\w_]+\.future\b)',
      );
      final violations = <String>[];

      for (final file in dartFilesUnder(libDir)) {
        // Allow the backward-compatibility test bridge in innertube_config_service.dart
        if (file.uri.pathSegments.last == 'innertube_config_service.dart') continue;
        final lines = stripComments(file.readAsStringSync()).split('\n');
        for (int i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trim();
          if (trimmed.isEmpty) continue;
          if (badCompleteRegex.hasMatch(trimmed)) {
            violations.add('${file.path}:${i + 1}: $trimmed');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Never pass await or completer.future directly into Completer.complete():\n${violations.join('\n')}',
      );
    });

    test('7. All streamsClient.getManifest calls must specify ytClients', () {
      final violations = <String>[];

      for (final file in dartFilesUnder(libDir)) {
        final lines = file.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          if (lines[i].contains('streamsClient.getManifest(')) {
            final end = (i + 10) < lines.length ? i + 10 : lines.length;
            final window = lines.sublist(i, end).join('\n');
            if (!window.contains('ytClients:')) {
              violations.add('${file.path}:${i + 1}: ${lines[i].trim()}');
            }
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'All streamsClient.getManifest calls must pass explicit ytClients:\n${violations.join('\n')}',
      );
    });

    test('8. Direct http.get/post/send calls in services/ must specify timeout()', () {
      final httpCallRegex = RegExp(r'\b(?:http|_http|_client|_innertubeHttpClient)\.(get|post|put|delete|send)\s*\(');
      final servicesDir = Directory('lib/services');
      final violations = <String>[];

      for (final file in dartFilesUnder(servicesDir)) {
        final lines = stripComments(file.readAsStringSync()).split('\n');
        for (int i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trim();
          if (trimmed.isEmpty) continue;
          if (httpCallRegex.hasMatch(trimmed)) {
            final end = (i + 16) < lines.length ? i + 16 : lines.length;
            final window = lines.sublist(i, end).join('\n');
            if (!window.contains('.timeout(')) {
              violations.add('${file.path}:${i + 1}: $trimmed');
            }
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'All network calls in lib/services/ must attach .timeout(...):\n${violations.join('\n')}',
      );
    });

    test('9. Testing-only override helpers must not be invoked inside lib/', () {
      final overrideCallRegex = RegExp(
        r'\b(setCustomConfigForTesting|setConfigsForTesting|setTestingOverrides)\s*\(',
      );
      final violations = <String>[];

      for (final file in dartFilesUnder(libDir)) {
        // Allow the backward-compatibility test bridge in innertube_config_service.dart
        if (file.uri.pathSegments.last == 'innertube_config_service.dart') continue;
        final lines = stripComments(file.readAsStringSync()).split('\n');
        for (int i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trim();
          if (trimmed.isEmpty) continue;
          // Allow the static method declarations themselves
          if (trimmed.startsWith('static void ')) continue;
          if (overrideCallRegex.hasMatch(trimmed)) {
            violations.add('${file.path}:${i + 1}: $trimmed');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Test override hooks must only be called from test/, never production lib/:\n${violations.join('\n')}',
      );
    });

    test('10. Test files calling Hive.init() must also call Hive.close()', () {
      final testDir = Directory('test');
      final violations = <String>[];

      for (final file in dartFilesUnder(testDir)) {
        if (file.uri.pathSegments.last == 'static_invariant_guard_test.dart') continue;
        final content = stripComments(file.readAsStringSync());
        if (content.contains('Hive.init(') && !content.contains('Hive.close()')) {
          violations.add(file.path);
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Every test file that initializes Hive must close it in tearDown/tearDownAll:\n${violations.join('\n')}',
      );
    });
  });
}
