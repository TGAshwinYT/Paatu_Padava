import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/track_entity.dart';
import 'package:paatu_padava_mobile/services/youtube/youtube_search_parser.dart';
import 'package:paatu_padava_mobile/services/youtube_client.dart';

void main() {
  final skipLive = Platform.environment['CI'] == 'true' ||
      Platform.environment['GITHUB_ACTIONS'] == 'true';

  final junkPattern = RegExp(
    r'\b(official video|lyrical|4k|8k|hd|full song)\b|\[[^\]]*\]',
    caseSensitive: false,
  );

  group('Deterministic WEB_REMIX Parser & Junk-Tag Stripping Tests', () {
    test('parseRemixSearchResponse extracts clean metadata and respects limit: 0', () {
      final fixture = <String, dynamic>{
        'contents': {
          'tabbedSearchResultsRenderer': {
            'tabs': [
              {
                'tabRenderer': {
                  'content': {
                    'sectionListRenderer': {
                      'contents': [
                        {
                          'musicShelfRenderer': {
                            'contents': [
                              {
                                'musicResponsiveListItemRenderer': {
                                  'playlistItemData': {'videoId': 'dQw4w9WgXcQ'},
                                  'flexColumns': [
                                    {
                                      'musicResponsiveListItemFlexColumnRenderer': {
                                        'text': {
                                          'runs': [
                                            {'text': 'Hukum [Official Video] (4K HD)'},
                                          ],
                                        },
                                      },
                                    },
                                    {
                                      'musicResponsiveListItemFlexColumnRenderer': {
                                        'text': {
                                          'runs': [
                                            {'text': 'Anirudh Ravichander - Topic'},
                                            {'text': ' • '},
                                            {'text': 'Jailer'},
                                            {'text': ' • '},
                                            {'text': '3:27'},
                                          ],
                                        },
                                      },
                                    },
                                  ],
                                },
                              },
                            ],
                          },
                        },
                      ],
                    },
                  },
                },
              },
            ],
          },
        },
      };

      final parsed = YouTubeSearchParser.parseRemixSearchResponse(fixture, limit: 5);
      expect(parsed, hasLength(1));
      expect(parsed.first.id, equals('dQw4w9WgXcQ'));
      expect(parsed.first.source, equals('youtube'));
      expect(junkPattern.hasMatch(parsed.first.title), isFalse,
          reason: 'Unstripped junk in parsed title: ${parsed.first.title}');

      expect(YouTubeSearchParser.parseRemixSearchResponse(fixture, limit: 0), isEmpty);
    });

    test('parseRemixSearchResponse handles empty and malformed payloads safely', () {
      expect(YouTubeSearchParser.parseRemixSearchResponse({}), isEmpty);
      expect(
        YouTubeSearchParser.parseRemixSearchResponse({'contents': 'unexpected-string'}),
        isEmpty,
      );
      expect(
        YouTubeSearchParser.parseRemixSearchResponse({
          'contents': {
            'tabbedSearchResultsRenderer': {'tabs': []},
          },
        }),
        isEmpty,
      );
    });

    test('cleanTitle strips bracketed, quality, and lyrical tags and handles empty queries', () async {
      final cleaned = YouTubeClient.cleanTitle('Naa Ready [Lyrical] (Official Video) 4K HD');
      expect(junkPattern.hasMatch(cleaned), isFalse);
      expect(cleaned.toLowerCase(), contains('naa ready'));

      expect(await YouTubeClient.searchTracks('', limit: 5), isEmpty);
    });
  });

  group('YouTube Music WEB_REMIX Live Search & Parsing Tests', () {
    test('searchTracks returns clean tracks when live', () async {
      final results = await YouTubeClient.searchTracks('Hukum Anirudh', limit: 5);
      expect(results, isA<List<TrackEntity>>());
      expect(results, isNotEmpty);

      final first = results.first;
      expect(first.id, isNotEmpty);
      expect(first.title, isNotEmpty);
      expect(first.artist, isNotEmpty);
      expect(first.source, equals('youtube'));
    }, skip: skipLive ? 'Skipped on CI (datacenter IPs blocked)' : null);

    test('searchMusicTracks strips video/quality tags when live', () async {
      final results = await YouTubeClient.searchMusicTracks('Naa Ready', limit: 5);
      expect(results, isA<List<TrackEntity>>());
      expect(results, isNotEmpty);

      for (final track in results) {
        expect(track.id, isNotEmpty);
        expect(track.title, isNotEmpty);
        expect(track.source, equals('youtube'));
        expect(junkPattern.hasMatch(track.title), isFalse,
            reason: 'Unstripped junk in title: ${track.title}');
      }
    }, skip: skipLive ? 'Skipped on CI (datacenter IPs blocked)' : null);
  });
}
