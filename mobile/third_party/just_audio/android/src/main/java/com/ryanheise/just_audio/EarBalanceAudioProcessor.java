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
 *   3. 3 ms Look-Ahead Peak Limiter (-1.0 dBFS ceiling, O(1) monotonic deque)
 *
 * Mono input is up-mixed to 2-channel stereo output so favoring Right/Left
 * correctly attenuates only the opposite ear. Unsupported formats return
 * {@link AudioFormat#NOT_SET} instead of throwing.
 */
public class EarBalanceAudioProcessor extends BaseAudioProcessor {
    // -1.0 dBFS = 10^(-1 / 20)
    public static final float LIMITER_CEILING = 0.89125094f;
    private static final float RAMP_TIME_SECONDS = 0.020f;
    private static final float LOOKAHEAD_SECONDS = 0.003f;
    private static final float RELEASE_TIME_SECONDS = 0.050f;

    private int sampleRate = 44100;
    private int inputChannelCount = 2;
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
    private long frameSeq = 0L;

    // Pre-allocated O(1) monotonic decreasing deque for exact 3 ms look-ahead peak
    private long[] peakSeq = new long[0];
    private float[] peakVal = new float[0];
    private int peakHead = 0;
    private int peakTail = 0;
    private int peakSize = 0;

    // Peak limiter envelope
    private float limiterGain = 1.0f;
    private float releaseCoeff = 0.001f;

    @Override
    protected AudioFormat onConfigure(AudioFormat inputAudioFormat) {
        encoding = C.ENCODING_INVALID;
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT
                && inputAudioFormat.encoding != C.ENCODING_PCM_FLOAT) {
            return AudioFormat.NOT_SET;
        }
        if (inputAudioFormat.channelCount != 1 && inputAudioFormat.channelCount != 2) {
            return AudioFormat.NOT_SET;
        }

        sampleRate = inputAudioFormat.sampleRate > 0 ? inputAudioFormat.sampleRate : 44100;
        inputChannelCount = inputAudioFormat.channelCount;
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
        frameSeq = 0L;
        peakSeq = new long[ringCapacity + 2];
        peakVal = new float[ringCapacity + 2];
        peakHead = 0;
        peakTail = 0;
        peakSize = 0;
        limiterGain = 1.0f;

        if (!gainsInitialized) {
            EarBalanceState.Snapshot snap = EarBalanceState.getSnapshot();
            currentLeftGain = snap.leftGain;
            currentRightGain = snap.rightGain;
            gainsInitialized = true;
        }

        // Always output stereo so mono sources can be balanced per ear.
        return (inputChannelCount == 2)
                ? inputAudioFormat
                : new AudioFormat(sampleRate, 2, encoding);
    }

    @Override
    public void queueInput(ByteBuffer inputBuffer) {
        int remaining = inputBuffer.remaining();
        if (remaining == 0) return;

        int bytesPerSample = (encoding == C.ENCODING_PCM_FLOAT) ? 4 : 2;
        int inFrameBytes = bytesPerSample * inputChannelCount;
        int outFrameBytes = bytesPerSample * 2;
        int inputFrames = remaining / inFrameBytes;
        if (inputFrames <= 0) return;

        EarBalanceState.Snapshot snap = EarBalanceState.getSnapshot();
        float targetL = snap.leftGain;
        float targetR = snap.rightGain;
        boolean mono = snap.mono;

        boolean isNeutral = snap.isNeutral
                && Math.abs(currentLeftGain - 1.0f) < 1e-4f
                && Math.abs(currentRightGain - 1.0f) < 1e-4f;

        if (isNeutral && ringCount == 0) {
            if (inputChannelCount == 2) {
                // Bit-exact zero-overhead pass-through when neutral
                ByteBuffer out = replaceOutputBuffer(remaining);
                out.put(inputBuffer);
                out.flip();
                return;
            }
            // Bit-exact mono -> stereo duplicate without conversion or limiting
            ByteBuffer out = replaceOutputBuffer(inputFrames * outFrameBytes);
            copyMonoToStereo(inputBuffer, out, inputFrames);
            out.flip();
            return;
        }

        int outCapacity = (inputChannelCount == 2)
                ? (remaining + ringCount * outFrameBytes)
                : ((inputFrames + ringCount) * outFrameBytes);
        ByteBuffer out = replaceOutputBuffer(outCapacity);

        if (isNeutral) {
            // Drain remaining look-ahead frames once, then pass through bit-exactly
            drainRing(out);
            if (inputChannelCount == 2) {
                out.put(inputBuffer);
            } else {
                copyMonoToStereo(inputBuffer, out, inputFrames);
            }
            out.flip();
            return;
        }

        for (int i = 0; i < inputFrames; i++) {
            float inL;
            float inR;
            if (encoding == C.ENCODING_PCM_FLOAT) {
                inL = inputBuffer.getFloat();
                inR = (inputChannelCount == 2) ? inputBuffer.getFloat() : inL;
            } else {
                inL = inputBuffer.getShort() / 32768.0f;
                inR = (inputChannelCount == 2) ? (inputBuffer.getShort() / 32768.0f) : inL;
            }

            // 1. Mono downmix (if enabled)
            if (mono && inputChannelCount == 2) {
                float mid = 0.5f * (inL + inR);
                inL = mid;
                inR = mid;
            }

            // 2. Smooth 20 ms ramp toward target L/R balance + symmetric make-up gain
            currentLeftGain = stepGain(currentLeftGain, targetL, rampStepPerFrame);
            currentRightGain = stepGain(currentRightGain, targetR, rampStepPerFrame);
            float procL = inL * currentLeftGain;
            float procR = inR * currentRightGain;

            float framePeak = Math.max(Math.abs(procL), Math.abs(procR));
            pushPeak(frameSeq++, framePeak);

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

                long readSeq = frameSeq - ringCapacity - 1;
                emitLimitedFrame(out, delayedL, delayedR, readSeq);
            }
        }

        out.flip();
    }

    private void copyMonoToStereo(ByteBuffer inputBuffer, ByteBuffer out, int inputFrames) {
        if (encoding == C.ENCODING_PCM_FLOAT) {
            for (int i = 0; i < inputFrames; i++) {
                float s = inputBuffer.getFloat();
                out.putFloat(s);
                out.putFloat(s);
            }
        } else {
            for (int i = 0; i < inputFrames; i++) {
                short s = inputBuffer.getShort();
                out.putShort(s);
                out.putShort(s);
            }
        }
    }

    @Override
    protected void onQueueEndOfStream() {
        if (ringCount <= 0) return;
        int bytesPerSample = (encoding == C.ENCODING_PCM_FLOAT) ? 4 : 2;
        int outFrameBytes = bytesPerSample * 2;
        ByteBuffer out = replaceOutputBuffer(ringCount * outFrameBytes);
        drainRing(out);
        out.flip();
    }

    private void drainRing(ByteBuffer out) {
        while (ringCount > 0) {
            long readSeq = frameSeq - ringCount;
            float delayedL = ringL[ringReadIdx];
            float delayedR = ringR[ringReadIdx];
            ringReadIdx = (ringReadIdx + 1) % ringCapacity;
            ringCount--;
            emitLimitedFrame(out, delayedL, delayedR, readSeq);
        }
    }

    @Override
    protected void onFlush() {
        ringWriteIdx = 0;
        ringReadIdx = 0;
        ringCount = 0;
        frameSeq = 0L;
        peakHead = 0;
        peakTail = 0;
        peakSize = 0;
        limiterGain = 1.0f;
        EarBalanceState.Snapshot snap = EarBalanceState.getSnapshot();
        currentLeftGain = snap.leftGain;
        currentRightGain = snap.rightGain;
    }

    @Override
    protected void onReset() {
        onFlush();
        gainsInitialized = false;
        encoding = C.ENCODING_INVALID;
    }

    private void pushPeak(long seq, float val) {
        int cap = peakSeq.length;
        if (cap == 0) return;
        while (peakSize > 0) {
            int lastIdx = (peakTail - 1 + cap) % cap;
            if (peakVal[lastIdx] <= val) {
                peakTail = lastIdx;
                peakSize--;
            } else {
                break;
            }
        }
        peakSeq[peakTail] = seq;
        peakVal[peakTail] = val;
        peakTail = (peakTail + 1) % cap;
        peakSize++;
    }

    private long lastLookAheadPeakSeq = 0L;

    private float queryLookAheadPeak(long minValidSeq, float delayedPeak) {
        int cap = peakSeq.length;
        while (peakSize > 0 && peakSeq[peakHead] < minValidSeq) {
            peakHead = (peakHead + 1) % cap;
            peakSize--;
        }
        float peak;
        if (peakSize > 0 && peakVal[peakHead] > delayedPeak) {
            peak = peakVal[peakHead];
            lastLookAheadPeakSeq = peakSeq[peakHead];
        } else {
            peak = delayedPeak;
            lastLookAheadPeakSeq = minValidSeq;
        }
        if (peakSize > 0 && peakSeq[peakHead] == minValidSeq) {
            peakHead = (peakHead + 1) % cap;
            peakSize--;
        }
        return peak;
    }

    private void emitLimitedFrame(ByteBuffer out, float delayedL, float delayedR, long readSeq) {
        float delayedPeak = Math.max(Math.abs(delayedL), Math.abs(delayedR));
        float lookAheadPeak = queryLookAheadPeak(readSeq, delayedPeak);

        float neededGain = (lookAheadPeak > LIMITER_CEILING)
                ? (LIMITER_CEILING / lookAheadPeak)
                : 1.0f;
        float delayedNeededGain = (delayedPeak > LIMITER_CEILING)
                ? (LIMITER_CEILING / delayedPeak)
                : 1.0f;

        if (neededGain < limiterGain) {
            // Linear attack over remaining frames until the look-ahead peak reaches the read pointer
            long framesUntilPeak = Math.max(1L, lastLookAheadPeakSeq - readSeq);
            limiterGain += (neededGain - limiterGain) / framesUntilPeak;
        } else {
            limiterGain += (neededGain - limiterGain) * releaseCoeff;
        }
        if (limiterGain > delayedNeededGain) {
            limiterGain = delayedNeededGain;
        }

        float outL = clampSample(delayedL * limiterGain);
        float outR = clampSample(delayedR * limiterGain);

        if (encoding == C.ENCODING_PCM_FLOAT) {
            out.putFloat(outL);
            out.putFloat(outR);
        } else {
            out.putShort(floatToPcm16(outL));
            out.putShort(floatToPcm16(outR));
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
