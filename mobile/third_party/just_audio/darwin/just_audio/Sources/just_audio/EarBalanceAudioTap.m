#import "./include/just_audio/EarBalanceAudioTap.h"
#import <MediaToolbox/MediaToolbox.h>
#import <AudioToolbox/AudioToolbox.h>
#include <math.h>
#include <stdatomic.h>

static NSString *const kEarBalDbKey = @"paatu_ear_balance_db";
static NSString *const kEarMakeupDbKey = @"paatu_ear_makeup_db";
static NSString *const kEarMonoKey = @"paatu_ear_mono";
static NSString *const kEarRouteKey = @"paatu_ear_route_type";

// Limiter ceiling: -1.0 dBFS = 10^(-1/20) ~= 0.891250938
static const float kLimiterCeiling = 0.891250938f;

// Atomic packed/scalar state read by real-time audio render thread.
static _Atomic float gTargetLeftGain = 1.0f;
static _Atomic float gTargetRightGain = 1.0f;
static _Atomic BOOL gTargetMono = NO;
static _Atomic BOOL gInitialized = NO;

typedef struct {
    Float64 sampleRate;
    UInt32 formatFlags;
    UInt32 channelsPerFrame;
    UInt32 bitsPerChannel;
    float currentLeftGain;
    float currentRightGain;
} EarBalanceTapContext;

static float dbToLinear(double db) {
    return (float)pow(10.0, db / 20.0);
}

static BOOL isHeadphoneRouteActiveOnOS(void) {
#if !TARGET_OS_OSX
    AVAudioSession *session = [AVAudioSession sharedInstance];
    AVAudioSessionRouteDescription *route = session.currentRoute;
    for (AVAudioSessionPortDescription *output in route.outputs) {
        NSString *port = output.portType;
        if ([port isEqualToString:AVAudioSessionPortHeadphones] ||
            [port isEqualToString:AVAudioSessionPortBluetoothA2DP] ||
            [port isEqualToString:AVAudioSessionPortBluetoothHFP] ||
            [port isEqualToString:AVAudioSessionPortBluetoothLE] ||
            [port isEqualToString:AVAudioSessionPortUsbAudio]) {
            return YES;
        }
    }
    return NO;
#else
    return YES;
#endif
}

static void updateAtomicGains(double balanceDb, double makeupDb, BOOL mono, BOOL isHeadphones) {
    double clampedBal = fmax(-24.0, fmin(24.0, balanceDb));
    double clampedMakeup = fmax(0.0, fmin(3.0, makeupDb));

    float leftGain = 1.0f;
    float rightGain = 1.0f;
    if (isHeadphones) {
        double leftAttenDb = (clampedBal > 0.0) ? -clampedBal : 0.0;
        double rightAttenDb = (clampedBal < 0.0) ? clampedBal : 0.0;
        leftGain = dbToLinear(leftAttenDb + clampedMakeup);
        rightGain = dbToLinear(rightAttenDb + clampedMakeup);
    }

    atomic_store_explicit(&gTargetLeftGain, leftGain, memory_order_relaxed);
    atomic_store_explicit(&gTargetRightGain, rightGain, memory_order_relaxed);
    atomic_store_explicit(&gTargetMono, isHeadphones ? mono : NO, memory_order_relaxed);
}

static void ensureColdStartInitialized(void) {
    BOOL expected = NO;
    if (!atomic_compare_exchange_strong(&gInitialized, &expected, YES)) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    double balanceDb = [defaults doubleForKey:kEarBalDbKey];
    double makeupDb = [defaults doubleForKey:kEarMakeupDbKey];
    BOOL mono = [defaults boolForKey:kEarMonoKey];
    NSString *routeType = [defaults stringForKey:kEarRouteKey] ?: @"speaker";
    BOOL isHeadphones = [routeType isEqualToString:@"headphones"] && isHeadphoneRouteActiveOnOS();
    updateAtomicGains(balanceDb, makeupDb, mono, isHeadphones);
}

static void tapInitCallback(MTAudioProcessingTapRef tap, void *clientInfo, void **tapStorageOut) {
    EarBalanceTapContext *ctx = (EarBalanceTapContext *)calloc(1, sizeof(EarBalanceTapContext));
    ctx->sampleRate = 44100.0;
    ctx->currentLeftGain = atomic_load_explicit(&gTargetLeftGain, memory_order_relaxed);
    ctx->currentRightGain = atomic_load_explicit(&gTargetRightGain, memory_order_relaxed);
    *tapStorageOut = ctx;
}

static void tapFinalizeCallback(MTAudioProcessingTapRef tap) {
    EarBalanceTapContext *ctx = (EarBalanceTapContext *)MTAudioProcessingTapGetStorage(tap);
    if (ctx != NULL) {
        free(ctx);
    }
}

static void tapPrepareCallback(MTAudioProcessingTapRef tap,
                               CMItemCount maxFrames,
                               const AudioStreamBasicDescription *processingFormat) {
    EarBalanceTapContext *ctx = (EarBalanceTapContext *)MTAudioProcessingTapGetStorage(tap);
    if (ctx != NULL && processingFormat != NULL) {
        ctx->sampleRate = processingFormat->mSampleRate > 0 ? processingFormat->mSampleRate : 44100.0;
        ctx->formatFlags = processingFormat->mFormatFlags;
        ctx->channelsPerFrame = processingFormat->mChannelsPerFrame;
        ctx->bitsPerChannel = processingFormat->mBitsPerChannel;
    }
}

static void tapUnprepareCallback(MTAudioProcessingTapRef tap) {
    // Nothing to release.
}

static inline float softPeakLimit(float sample) {
    float absVal = fabsf(sample);
    if (absVal <= kLimiterCeiling) {
        return sample;
    }
    return (sample >= 0.0f) ? kLimiterCeiling : -kLimiterCeiling;
}

static void tapProcessCallback(MTAudioProcessingTapRef tap,
                               CMItemCount numberFrames,
                               MTAudioProcessingTapFlags flags,
                               AudioBufferList *bufferListInOut,
                               CMItemCount *numberFramesOut,
                               MTAudioProcessingTapFlags *flagsOut) {
    OSStatus status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, NULL, numberFramesOut);
    if (status != noErr || numberFramesOut == NULL || *numberFramesOut <= 0) {
        return;
    }

    EarBalanceTapContext *ctx = (EarBalanceTapContext *)MTAudioProcessingTapGetStorage(tap);
    if (ctx == NULL) {
        return;
    }

    float targetL = atomic_load_explicit(&gTargetLeftGain, memory_order_relaxed);
    float targetR = atomic_load_explicit(&gTargetRightGain, memory_order_relaxed);
    BOOL mono = atomic_load_explicit(&gTargetMono, memory_order_relaxed);

    // Fast bypass when neutral and non-mono.
    if (!mono &&
        fabsf(targetL - 1.0f) < 1e-4f &&
        fabsf(targetR - 1.0f) < 1e-4f &&
        fabsf(ctx->currentLeftGain - 1.0f) < 1e-4f &&
        fabsf(ctx->currentRightGain - 1.0f) < 1e-4f) {
        return;
    }

    // Only process 32-bit float PCM (standard AVPlayer / MTAudioProcessingTap format).
    BOOL isFloat = (ctx->formatFlags & kAudioFormatFlagIsFloat) != 0 && ctx->bitsPerChannel == 32;
    if (!isFloat) {
        return;
    }

    CMItemCount frames = *numberFramesOut;
    // 20 ms smoothing ramp
    float rampSamples = (float)(ctx->sampleRate * 0.02);
    float alpha = (rampSamples > 1.0f) ? (1.0f / rampSamples) : 1.0f;

    if (bufferListInOut->mNumberBuffers == 2 &&
        bufferListInOut->mBuffers[0].mData != NULL &&
        bufferListInOut->mBuffers[1].mData != NULL) {
        // Non-interleaved stereo
        float *left = (float *)bufferListInOut->mBuffers[0].mData;
        float *right = (float *)bufferListInOut->mBuffers[1].mData;
        for (CMItemCount i = 0; i < frames; i++) {
            ctx->currentLeftGain += (targetL - ctx->currentLeftGain) * alpha;
            ctx->currentRightGain += (targetR - ctx->currentRightGain) * alpha;
            float l = left[i];
            float r = right[i];
            if (mono) {
                float m = 0.5f * (l + r);
                l = m;
                r = m;
            }
            left[i] = softPeakLimit(l * ctx->currentLeftGain);
            right[i] = softPeakLimit(r * ctx->currentRightGain);
        }
    } else if (bufferListInOut->mNumberBuffers == 1 &&
               bufferListInOut->mBuffers[0].mNumberChannels == 2 &&
               bufferListInOut->mBuffers[0].mData != NULL) {
        // Interleaved stereo
        float *samples = (float *)bufferListInOut->mBuffers[0].mData;
        for (CMItemCount i = 0; i < frames; i++) {
            ctx->currentLeftGain += (targetL - ctx->currentLeftGain) * alpha;
            ctx->currentRightGain += (targetR - ctx->currentRightGain) * alpha;
            CMItemCount idx = i * 2;
            float l = samples[idx];
            float r = samples[idx + 1];
            if (mono) {
                float m = 0.5f * (l + r);
                l = m;
                r = m;
            }
            samples[idx] = softPeakLimit(l * ctx->currentLeftGain);
            samples[idx + 1] = softPeakLimit(r * ctx->currentRightGain);
        }
    }
}

@implementation EarBalanceAudioTap

+ (void)setBalanceDb:(double)balanceDb
            makeupDb:(double)makeupDb
                mono:(BOOL)mono
           routeType:(NSString *)routeType {
    atomic_store(&gInitialized, YES);
    BOOL isHeadphones = [routeType isEqualToString:@"headphones"];
    updateAtomicGains(balanceDb, makeupDb, mono, isHeadphones);

    NSString *routeCopy = [routeType copy];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_UTILITY, 0), ^{
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setDouble:balanceDb forKey:kEarBalDbKey];
        [defaults setDouble:makeupDb forKey:kEarMakeupDbKey];
        [defaults setBool:mono forKey:kEarMonoKey];
        [defaults setObject:routeCopy forKey:kEarRouteKey];
    });
}

+ (void)attachToPlayerItem:(AVPlayerItem *)playerItem {
    if (playerItem == nil || playerItem.audioMix != nil) {
        return;
    }
    ensureColdStartInitialized();

    AVAssetTrack *audioTrack = nil;
    for (AVPlayerItemTrack *itemTrack in playerItem.tracks) {
        if ([itemTrack.assetTrack.mediaType isEqualToString:AVMediaTypeAudio]) {
            audioTrack = itemTrack.assetTrack;
            break;
        }
    }
    if (audioTrack == nil) {
        return;
    }

    MTAudioProcessingTapCallbacks callbacks;
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.clientInfo = NULL;
    callbacks.init = tapInitCallback;
    callbacks.finalize = tapFinalizeCallback;
    callbacks.prepare = tapPrepareCallback;
    callbacks.unprepare = tapUnprepareCallback;
    callbacks.process = tapProcessCallback;

    MTAudioProcessingTapRef tap = NULL;
    OSStatus err = MTAudioProcessingTapCreate(kCFAllocatorDefault,
                                              &callbacks,
                                              kMTAudioProcessingTapCreationFlag_PostEffects,
                                              &tap);
    if (err != noErr || tap == NULL) {
        return;
    }

    AVMutableAudioMixInputParameters *inputParams =
        [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:audioTrack];
    inputParams.audioTapProcessor = tap;
    CFRelease(tap);

    AVMutableAudioMix *audioMix = [AVMutableAudioMix audioMix];
    audioMix.inputParameters = @[inputParams];
    playerItem.audioMix = audioMix;
}

@end
