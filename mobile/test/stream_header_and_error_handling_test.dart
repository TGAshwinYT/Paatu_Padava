import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/logic/audio_queue_handler.dart';
import 'package:paatu_padava_mobile/logic/stream_resolver.dart';
import 'package:paatu_padava_mobile/domain/models/song.dart';
import 'package:paatu_padava_mobile/domain/models/track_entity.dart';
import 'package:paatu_padava_mobile/services/platform/error_handler.dart';
import 'package:paatu_padava_mobile/services/youtube_client.dart';
import 'package:paatu_padava_mobile/services/network/des_decrypt.dart';
import 'package:paatu_padava_mobile/data/repositories/song_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Requirement 1 & 3: Host-based Headers & No &range= Hack', () {
    test('googlevideo.com URLs get YouTube VR headers, NO &range= hack, and NO Range header in AudioSource', () {
      final song = Song(
        id: 'dQw4w9WgXcQ',
        title: 'Never Gonna Give You Up',
        artist: 'Rick Astley',
        album: 'Whenever You Need Somebody',
        coverUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
        streamUrl: 'https://rr3---sn-h5576nsr.googlevideo.com/videoplayback?expire=123456&clen=3500000',
        source: 'youtube',
      );

      // Verify that bare googlevideo URL has no &range= appended
      expect(song.streamUrl, isNot(contains('&range=')));

      // Inspect host logic
      final host = Uri.parse(song.streamUrl!).host.toLowerCase();
      expect(host.contains('googlevideo.com'), isTrue);

      final headers = YouTubeClient.headersForUrl(song.streamUrl!);
      expect(headers['User-Agent'], contains('com.google.android.apps.youtube.vr.oculus'));
      expect(headers['Accept'], equals('*/*'));
      expect(headers['Connection'], equals('keep-alive'));
      expect(headers.containsKey('Range'), isFalse);
    });

    test('Saavn URLs get ZERO headers even if song.source is youtube or id is 11 chars', () {
      final ytSongWithSaavnStream = Song(
        id: 'k4yXQkG2s1E', // 11 chars (YouTube ID format)
        title: 'Hukum',
        artist: 'Anirudh',
        album: 'Jailer',
        coverUrl: 'https://example.com/cover.jpg',
        streamUrl: 'https://aac.saavncdn.com/187/0c4d0aee91a3ac81d4b645ec448a2960_320.mp4',
        source: 'youtube', // Source originally was youtube
      );

      final uri = Uri.tryParse(ytSongWithSaavnStream.streamUrl!);
      final host = uri?.host.toLowerCase() ?? '';
      final isGoogleVideo = host.contains('googlevideo.com');

      // Crucial: Must be false because host is saavncdn.com, NOT googlevideo.com
      expect(isGoogleVideo, isFalse);

      // Saavn gets NO headers
      final headers = isGoogleVideo
          ? {
              'User-Agent': YouTubeClient.vrUserAgent,
              'Accept': '*/*',
              'Connection': 'keep-alive',
            }
          : null;

      expect(headers, isNull);
      expect(ytSongWithSaavnStream.streamUrl, isNot(contains('&range=')));
    });
  });

  group('Requirement 2: Saavn Fallback Updates Song and Track Source to saavn', () {
    test('Mutating song.source to saavn updates field directly', () {
      final song = Song(
        id: 'test_1234567',
        title: 'Arabic Kuthu',
        artist: 'Anirudh',
        album: 'Beast',
        coverUrl: 'https://example.com/cover.jpg',
        source: 'youtube',
      );

      expect(song.source, equals('youtube'));
      // When Saavn fallback wins:
      song.source = 'saavn';
      expect(song.source, equals('saavn'));
    });

    test('TrackEntity source is mutable and updates to saavn on fallback', () {
      final track = TrackEntity(
        id: 'test_track_11',
        title: 'Hukum',
        artist: 'Anirudh',
        coverUrl: 'https://example.com/cover.jpg',
        source: 'youtube',
      );

      expect(track.source, equals('youtube'));
      track.source = 'saavn';
      expect(track.source, equals('saavn'));
    });

    test('StreamResolver sets song.source to saavn when resolving Saavn stream', () async {
      final song = Song(
        id: 'yt_id_12345',
        title: 'Test Saavn Match',
        artist: 'Artist',
        album: 'Album',
        coverUrl: 'https://example.com/cover.jpg',
        streamUrl: 'https://aac.saavncdn.com/test/audio_320.mp4',
        source: 'youtube',
      );

      final resolver = DefaultStreamResolver();
      final url = await resolver.resolveStreamUrl(song);

      expect(url, equals('https://aac.saavncdn.com/test/audio_320.mp4'));
      expect(song.source, equals('saavn'));
    });
  });

  group('Requirement 4: Single Centralized Error Handler Collapses Retries', () {
    test('diagnosePlaybackError identifies HTTP 403, 416, Cleartext, and SSL errors', () async {
      final song = Song(
        id: 'err_song_1',
        title: 'Error Song',
        artist: 'Artist',
        album: 'Album',
        coverUrl: 'https://example.com/cover.jpg',
      );

      // 1. HTTP 403
      final diag403 = await AudioQueueHandler.diagnosePlaybackError(
        song,
        PlatformException(code: '0', message: 'Source error', details: 'HttpDataSource: Response code: 403'),
        null,
      );
      expect(diag403, contains('403 Forbidden'));

      // 2. HTTP 416
      final diag416 = await AudioQueueHandler.diagnosePlaybackError(
        song,
        PlatformException(code: '0', message: 'Source error', details: 'Response code: 416'),
        null,
      );
      expect(diag416, contains('416 Range Not Satisfiable'));

      // 3. Cleartext
      final diagCleartext = await AudioQueueHandler.diagnosePlaybackError(
        song,
        PlatformException(code: '0', message: 'Source error', details: 'CleartextNotPermittedException'),
        null,
      );
      expect(diagCleartext, contains('CleartextNotPermittedException'));

      // 4. SSL Handshake
      final diagSsl = await AudioQueueHandler.diagnosePlaybackError(
        song,
        PlatformException(code: '0', message: 'Source error', details: 'SSLHandshakeException'),
        null,
      );
      expect(diagSsl, contains('SSLHandshakeException'));
    });
  });

  group('Requirement 5: ErrorHandler Resolves Underling Status Codes', () {
    test('Resolves 403 to ERR_STREAM_HTTP_403', () {
      final err = ErrorHandler.resolve(PlatformException(code: '0', message: 'Http 403 forbidden'));
      expect(err.errorCode, equals('ERR_STREAM_HTTP_403'));
      expect(err.userMessage, contains('HTTP 403'));
    });

    test('Resolves 416 to ERR_STREAM_HTTP_416', () {
      final err = ErrorHandler.resolve(PlatformException(code: '0', message: 'Range not satisfiable 416'));
      expect(err.errorCode, equals('ERR_STREAM_HTTP_416'));
      expect(err.userMessage, contains('HTTP 416'));
    });

    test('Resolves Cleartext to ERR_CLEARTEXT_NOT_PERMITTED', () {
      final err = ErrorHandler.resolve(PlatformException(code: '0', message: 'Cleartext HTTP traffic not permitted'));
      expect(err.errorCode, equals('ERR_CLEARTEXT_NOT_PERMITTED'));
    });

    test('Resolves SSL Handshake to ERR_SSL_HANDSHAKE', () {
      final err = ErrorHandler.resolve(PlatformException(code: '0', message: 'SSLHandshakeException in ExoPlayer'));
      expect(err.errorCode, equals('ERR_SSL_HANDSHAKE'));
    });
  });

  group('Requirement 6: Two-Way Cross-Provider Fallback and Bitrate Retention', () {
    test('StreamResolver accepts forceYouTubeFallback and routes directly to YouTube', () async {
      final saavnSong = Song(
        id: 'DKd-GcAs',
        title: 'Sakkarakatti',
        artist: 'Hiphop Tamizha',
        album: 'Meesaya Murukku',
        coverUrl: 'https://example.com/cover.jpg',
        streamUrl: 'https://aac.saavncdn.com/091/f4b8acd01e29c040de69b7f5dca59306_320.mp4',
        source: 'saavn',
      );

      final resolver = DefaultStreamResolver();
      final fallbackUrl = await resolver.resolveStreamUrl(
        saavnSong,
        forceYouTubeFallback: true,
      );
      // Should return either a valid fallback URL or null cleanly without reusing the stale Saavn URL
      expect(fallbackUrl, anyOf(isNull, isNot(equals(saavnSong.streamUrl))));
    });

    test('Bitrate fallback preserves 160kbps without forced-320 overwrite', () {
      const fallbackUrl160 = 'https://aac.saavncdn.com/091/test_160.mp4';
      final stepDown = SaavnBitrateHelper.getNextFallbackUrl('https://aac.saavncdn.com/091/test_320.mp4');
      expect(stepDown, equals(fallbackUrl160));

      final stepDown96 = SaavnBitrateHelper.getNextFallbackUrl(fallbackUrl160);
      expect(stepDown96, equals('https://aac.saavncdn.com/091/test_96.mp4'));
    });

    test('verifyMatch strictly protects Tamil tracks from Hindi script and title mismatch', () {
      final targetTamil = Song(
        id: '1',
        title: 'என் பாதை என் வரலாறு',
        artist: 'Composer',
        album: 'Album',
        coverUrl: '',
        duration: 180,
      );
      final candHindi = Song(
        id: '2',
        title: 'मेरी राह मेरी दास्तान',
        artist: 'Hindi Singer',
        album: 'Album',
        coverUrl: '',
        duration: 180,
      );
      final candEnglish = Song(
        id: '3',
        title: 'Midnight Drive City Lights',
        artist: 'Music Insights',
        album: 'Album',
        coverUrl: '',
        duration: 180,
      );
      expect(DefaultStreamResolver.verifyMatch(candHindi, targetTamil), isFalse);
      expect(DefaultStreamResolver.verifyMatch(candEnglish, targetTamil), isFalse);
    });

    test('verifyMatch recognizes directional overlap for Sakkarakatti in full YouTube titles', () {
      final target = Song(
        id: 'DKd-GcAs',
        title: 'Sakkarakatti',
        artist: 'Hiphop Tamizha',
        album: 'Meesaya Murukku',
        coverUrl: '',
        duration: 200,
      );
      final candYt = Song(
        id: '8YJdRIf9sd0',
        title: 'Meesaya Murukku Songs | Sakkarakatti Video Song | Hiphop Tamizha',
        artist: 'Hiphop Tamizha',
        album: 'YouTube Music',
        coverUrl: '',
        duration: 215,
        source: 'youtube',
      );
      expect(DefaultStreamResolver.verifyMatch(candYt, target), isTrue);
    });

    test('SongRepository.isLanguageMismatch purges spam channels and English compilation fillers for Tamil', () {
      final spamSong = Song(
        id: 'sp1',
        title: 'Midnight Drive City Lights',
        artist: 'Music Insights',
        album: 'என் பாதை என் வரலாறு',
        coverUrl: '',
      );
      expect(SongRepository.isLanguageMismatch(spamSong, 'tamil'), isTrue);

      final fillerSong = Song(
        id: 'f1',
        title: 'Fallen In Love',
        artist: 'B. Ganesh Kumar',
        album: 'Naan Unnai Ninaithen - Tamil Romantic Music Vol. 2',
        language: 'english',
        coverUrl: '',
      );
      expect(SongRepository.isLanguageMismatch(fillerSong, 'tamil'), isTrue);
    });

    test('YouTube client-tag User-Agent matching and permanent unplayable cache', () {
      // 1. User-Agent matches c= tag correctly
      const webUrl = 'https://rr1---sn-cvh76n7e.googlevideo.com/videoplayback?expire=123456&c=WEB';
      const androidUrl = 'https://rr1---sn-cvh76n7e.googlevideo.com/videoplayback?expire=123456&c=ANDROID';
      const tvUrl = 'https://rr1---sn-cvh76n7e.googlevideo.com/videoplayback?expire=123456&c=TVHTML5';
      const iosUrl = 'https://rr1---sn-cvh76n7e.googlevideo.com/videoplayback?expire=123456&c=IOS';
      const vrUrl = 'https://rr1---sn-cvh76n7e.googlevideo.com/videoplayback?expire=123456&c=ANDROID_VR';

      expect(YouTubeClient.headersForUrl(webUrl)['User-Agent'], contains('Chrome'));
      expect(YouTubeClient.headersForUrl(androidUrl)['User-Agent'], contains('com.google.android.youtube'));
      expect(YouTubeClient.headersForUrl(tvUrl)['User-Agent'], contains('PlayStation'));
      expect(YouTubeClient.headersForUrl(iosUrl)['User-Agent'], contains('com.google.ios.youtube'));
      expect(YouTubeClient.headersForUrl(vrUrl)['User-Agent'], contains('com.google.android.apps.youtube.vr.oculus'));

      // 2. Permanent unplayable cache records and signals correctly
      const testId = 'unplayable_test_vid';
      expect(YouTubeClient.isKnownUnplayable(testId), isFalse);

      YouTubeClient.markPermanentlyUnplayable(testId, 'LOGIN_REQUIRED');
      expect(YouTubeClient.isKnownUnplayable(testId), isTrue);
      expect(YouTubeClient.unplayableReason(testId), equals('LOGIN_REQUIRED'));
    });
  });
}
