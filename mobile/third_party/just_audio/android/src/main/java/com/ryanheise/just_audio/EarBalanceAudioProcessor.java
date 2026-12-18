package com.ryanheise.just_audio;

import androidx.media3.common.C;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.common.audio.BaseAudioProcessor;
import java.nio.ByteBuffer;

/**
 * Per-AudioSink pure-Java AudioProcessor for L/R Ear Balance, Mono Downmix,
 * Symmetric Make-Up Gain, and 3 ms Look-Ahead Peak Limiting (-1.0 dBFS ceiling).
 *
 * Processing order per stereo frame:
 *   1. Mono Downmix (if enabled): m = 0.5 * (L + R); L = m; R = m
 *   2. L/R Balance Attenuation + Symmetric Make-Up Gain (20 ms linear ramp)
 *   3. 3 ms Look-Ahead Peak Limiter (-1.0 dBFS ceiling)
 */
public class EarBalanceAudioProcessor extends BaseAudioProcessor {
    // -1.0 dBFS = 10^(-1 / 20)
    public static final float LIMITER_CEILING = 0.89125094f;
    private static final float RAMP_TIME_SECONDS = 0.020f;
    private static final float LOOKAHEAD_SECONDS = 0.003f;
    private static final float RELEASE_TIME_SECONDS = 0.050f;

    private int sampleRate = 44100;
    private int channelCount = 2;
    private int encoding = C.ENCODING_INVALID;

    private float currentLeftGain = 1.0f;
    private float currentRightGain = 1.0f;
    private float rampStepPerFrame = 0.001f;
    private boolean gainsInitialized = false;

    // 3 ms look-ahead circular ring buffer (always interleaved stereo L, R)
    private float[] ringL = new float[0];
    private float[] ringR = new float[0];
    private int ringCapacity = 0;
    private int ringWriteIdx = 0;
    private int ringReadIdx = 0;
    private int ringCount = 0;

    // Peak limiter envelope
    private float limiterGain = 1.0f;
    private float releaseCoeff = 0.001f;

    @Override
    protected AudioFormat onConfigure(AudioFormat inputAudioFormat)
            throws UnhandledAudioFormatException {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT
                && inputAudioFormat.encoding != C.ENCODING_PCM_FLOAT) {
            throw new UnhandledAudioFormatException(inputAudioFormat);
        }
        if (inputAudioFormat.channelCount != 1 && inputAudioFormat.channelCount != 2) {
            throw new UnhandledAudioFormatException(inputAudioFormat);
        }

        sampleRate = inputAudioFormat.sampleRate > 0 ? inputAudioFormat.sampleRate : 44100;
        channelCount = inputAudioFormat.channelCount;
        encoding = inputAudioFormat.encoding;

        int rampFrames = Math.max(1, Math.round(sampleRate * RAMP_TIME_SECONDS));
        rampStepPerFrame = 1.0f / rampFrames;
        releaseCoeff = 1.0f / Math.max(1, Math.round(sampleRate * RELEASE_TIME_SECONDS));

        ringCapacity = Math.max(1, Math.round(sampleRate * LOOKAHEAD_SECONDS));
        ringL = new float[ringCapacity];
        ringR = new float[ringCapacity];
        ringWriteIdx = 0;
        ringReadIdx = 0;
        ringCount = 0;
        limiterGain = 1.0f;

        if (!gainsInitialized) {
            float[] initial = EarBalanceState.computeChannelGains(
                    EarBalanceState.getTargetBalanceDb(),
                    EarBalanceState.getTargetMakeupDb());
            currentLeftGain = initial[0];
            currentRightGain = initial[1];
            gainsInitialized = true;
        }

        return inputAudioFormat;
    }

    @Override
    public boolean isActive() {
        return encoding == C.ENCODING_PCM_16BIT || encoding == C.ENCODING_PCM_FLOAT;
    }

    @Override
    public void queueInput(ByteBuffer inputBuffer) {
        int remaining = inputBuffer.remaining();
        if (remaining == 0) return;

        int bytesPerSample = (encoding == C.ENCODING_PCM_FLOAT) ? 4 : 2;
        int frameBytes = bytesPerSample * channelCount;
        int inputFrames = remaining / frameBytes;
        if (inputFrames <= 0) return;

        float[] targetGains = EarBalanceState.computeChannelGains(
                EarBalanceState.getTargetBalanceDb(),
                EarBalanceState.getTargetMakeupDb());
        float targetL = targetGains[0];
        float targetR = targetGains[1];
        boolean mono = EarBalanceState.isMonoEnabled();

        // Worst-case output frames = inputFrames (never exceeds inputFrames while priming/steady)
        ByteBuffer out = replaceOutputBuffer(inputFrames * frameBytes);

        for (int i = 0; i < inputFrames; i++) {
            float inL;
            float inR;
            if (encoding == C.ENCODING_PCM_FLOAT) {
                inL = inputBuffer.getFloat();
                inR = (channelCount == 2) ? inputBuffer.getFloat() : inL;
            } else {
                inL = inputBuffer.getShort() / 32768.0f;
                inR = (channelCount == 2) ? (inputBuffer.getShort() / 32768.0f) : inL;
            }

            // 1. Mono downmix (if enabled)
            if (mono && channelCount == 2) {
                float mid = 0.5f * (inL + inR);
                inL = mid;
                inR = mid;
            }

            // 2. Smooth 20 ms ramp toward target L/R balance + symmetric make-up gain
            currentLeftGain = stepGain(currentLeftGain, targetL, rampStepPerFrame);
            currentRightGain = stepGain(currentRightGain, targetR, rampStepPerFrame);
            float procL = inL * currentLeftGain;
            float procR = inR * currentRightGain;

            // 3. Push into 3 ms look-ahead buffer; emit delayed frame once buffer is full
            if (ringCount < ringCapacity) {
                ringL[ringWriteIdx] = procL;
                ringR[ringWriteIdx] = procR;
                ringWriteIdx = (ringWriteIdx + 1) % ringCapacity;
                ringCount++;
            } else {
                float delayedL = ringL[ringReadIdx];
                float delayedR = ringR[ringReadIdx];
                ringReadIdx = (ringReadIdx + 1) % ringCapacity;

                ringL[ringWriteIdx] = procL;
                ringR[ringWriteIdx] = procR;
                ringWriteIdx = (ringWriteIdx + 1) % ringCapacity;

                emitLimitedFrame(out, delayedL, delayedR);
            }
        }

        out.flip();
    }

    @Override
    protected void onQueueEndOfStream() {
        if (ringCount <= 0) return;
        int bytesPerSample = (encoding == C.ENCODING_PCM_FLOAT) ? 4 : 2;
        int frameBytes = bytesPerSample * channelCount;
        ByteBuffer out = replaceOutputBuffer(ringCount * frameBytes);

        while (ringCount > 0) {
            float delayedL = ringL[ringReadIdx];
            float delayedR = ringR[ringReadIdx];
            ringReadIdx = (ringReadIdx + 1) % ringCapacity;
            ringCount--;
            emitLimitedFrame(out, delayedL, delayedR);
        }
        out.flip();
    }

    @Override
    protected void onFlush() {
        ringWriteIdx = 0;
        ringReadIdx = 0;
        ringCount = 0;
        limiterGain = 1.0f;
        float[] targetGains = EarBalanceState.computeChannelGains(
                EarBalanceState.getTargetBalanceDb(),
                EarBalanceState.getTargetMakeupDb());
        currentLeftGain = targetGains[0];
        currentRightGain = targetGains[1];
    }

    @Override
    protected void onReset() {
        onFlush();
        gainsInitialized = false;
        encoding = C.ENCODING_INVALID;
    }

    private void emitLimitedFrame(ByteBuffer out, float delayedL, float delayedR) {
        // Scan look-ahead window peak so gain reduction ramps smoothly before transient hits
        float lookAheadPeak = Math.max(Math.abs(delayedL), Math.abs(delayedR));
        for (int k = 0; k < ringCount; k++) {
            int idx = (ringReadIdx + k) % ringCapacity;
            float p = Math.max(Math.abs(ringL[idx]), Math.abs(ringR[idx]));
            if (p > lookAheadPeak) lookAheadPeak = p;
        }

        float neededGain = (lookAheadPeak > LIMITER_CEILING)
                ? (LIMITER_CEILING / lookAheadPeak)
                : 1.0f;
        if (neededGain < limiterGain) {
            // Fast attack over look-ahead window
            limiterGain += (neededGain - limiterGain) / Math.max(1, ringCapacity);
        } else {
            limiterGain += (neededGain - limiterGain) * releaseCoeff;
        }

        float outL = clampSample(delayedL * limiterGain);
        float outR = clampSample(delayedR * limiterGain);

        if (encoding == C.ENCODING_PCM_FLOAT) {
            out.putFloat(outL);
            if (channelCount == 2) out.putFloat(outR);
        } else {
            out.putShort(floatToPcm16(outL));
            if (channelCount == 2) out.putShort(floatToPcm16(outR));
        }
    }

    private static float stepGain(float current, float target, float maxStep) {
        float diff = target - current;
        if (Math.abs(diff) <= maxStep) return target;
        return current + (diff > 0 ? maxStep : -maxStep);
    }

    private static float clampSample(float v) {
        if (v > LIMITER_CEILING) return LIMITER_CEILING;
        if (v < -LIMITER_CEILING) return -LIMITER_CEILING;
        return v;
    }

    private static short floatToPcm16(float sample) {
        int val = Math.round(sample * 32767.0f);
        if (val > 32767) return 32767;
        if (val < -32768) return -32768;
        return (short) val;
    }
}
