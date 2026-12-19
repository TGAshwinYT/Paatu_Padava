import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/logic/audio_queue_handler.dart';

void main() {
  group('AudioQueueHandlerErrorRecovery.shouldRejectSameClientRetry', () {
    test('rejects identical URL and same googlevideo client tag', () {
      const vrUrl1 =
          'https://rr1---sn.googlevideo.com/videoplayback?itag=140&c=ANDROID_VR&clen=1000';
      const vrUrl2 =
          'https://rr2---sn.googlevideo.com/videoplayback?itag=251&c=ANDROID_VR&clen=2000';

      expect(
        AudioQueueHandlerErrorRecovery.shouldRejectSameClientRetry(vrUrl1, vrUrl1),
        isTrue,
      );
      expect(
        AudioQueueHandlerErrorRecovery.shouldRejectSameClientRetry(vrUrl1, vrUrl2),
        isTrue,
      );
    });

    test('allows different googlevideo client tag for rotation', () {
      const vrUrl =
          'https://rr1---sn.googlevideo.com/videoplayback?itag=140&c=ANDROID_VR&clen=1000';
      const iosUrl =
          'https://rr1---sn.googlevideo.com/videoplayback?itag=140&c=IOS&clen=1000';

      expect(
        AudioQueueHandlerErrorRecovery.shouldRejectSameClientRetry(vrUrl, iosUrl),
        isFalse,
      );
    });
  });
}
