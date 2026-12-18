#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Process-wide, thread-safe Ear Balance state & MTAudioProcessingTap factory
/// for iOS / macOS `just_audio` AVPlayerItem playback.
///
/// Processing order: Mono Downmix -> dB Balance (attenuates louder ear) ->
/// Symmetric Make-Up Gain (0..3 dB) -> Peak Limiter (-1.0 dBFS ceiling).
@interface EarBalanceAudioTap : NSObject

+ (void)setBalanceDb:(double)balanceDb
            makeupDb:(double)makeupDb
                mono:(BOOL)mono
           routeType:(NSString *)routeType;

/// Attaches an `AVMutableAudioMix` with an `MTAudioProcessingTap` to [playerItem]
/// if it has an audio track and does not already have an `audioMix`.
+ (void)attachToPlayerItem:(AVPlayerItem *)playerItem;

@end

NS_ASSUME_NONNULL_END
