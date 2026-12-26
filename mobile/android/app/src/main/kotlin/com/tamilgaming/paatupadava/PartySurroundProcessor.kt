package com.tamilgaming.paatupadava

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.roundToInt

/**
 * Party-only in-memory stereo PCM-16 surround processor.
 *
 * Implements:
 * - L / R / Center gain matrix (never saved to user settings or EarBalance).
 * - `L - R` stereo difference extraction for rear ambience with fallback floor.
 * - 1st-order high-pass filter to reduce bass distortion on small phone speakers.
 * - Sample-accurate circular delay buffer (e.g. 14 ms rear ambience delay).
 *
 * Thread-safety: callers must synchronize access (guarded by `RustAudioProcessor`).
 */
class PartySurroundProcessor {
    @Volatile
    var isEnabled: Boolean = false
        private set

    private var leftGain: Float = 1.0f
    private var rightGain: Float = 1.0f
    private var diffMix: Float = 0.0f
    private var fallbackFloor: Float = 0.0f
    private var highPassHz: Float = 0.0f
    private var delayMs: Int = 0
    private var sampleRate: Int = 48000

    // 1st-order HPF state per channel
    private var prevInL: Float = 0.0f
    private var prevOutL: Float = 0.0f
    private var prevInR: Float = 0.0f
    private var prevOutR: Float = 0.0f
    private var hpAlpha: Float = 1.0f

    // Stereo circular delay line (interleaved L, R)
    private var delayBuf: FloatArray = FloatArray(0)
    private var delayFrames: Int = 0
    private var writeIdx: Int = 0

    fun configure(
        enabled: Boolean,
        leftGain: Float,
        rightGain: Float,
        diffMix: Float,
        fallbackFloor: Float,
        highPassHz: Int,
        delayMs: Int,
        sampleRate: Int,
    ) {
        this.isEnabled = enabled
        this.leftGain = leftGain.coerceIn(0.0f, 1.5f)
        this.rightGain = rightGain.coerceIn(0.0f, 1.5f)
        this.diffMix = diffMix.coerceIn(0.0f, 1.0f)
        this.fallbackFloor = fallbackFloor.coerceIn(0.0f, 1.0f)
        this.highPassHz = highPassHz.coerceIn(0, 600).toFloat()
        this.delayMs = delayMs.coerceIn(0, 50)
        if (sampleRate > 0) {
            this.sampleRate = sampleRate
        }
        recomputeDerived()
        if (!enabled) {
            clearState()
        }
    }

    fun onSampleRateChanged(newSampleRate: Int) {
        if (newSampleRate > 0 && newSampleRate != sampleRate) {
            sampleRate = newSampleRate
            recomputeDerived()
        }
        clearState()
    }

    fun clearState() {
        prevInL = 0.0f
        prevOutL = 0.0f
        prevInR = 0.0f
        prevOutR = 0.0f
        delayBuf.fill(0.0f)
        writeIdx = 0
    }

    private fun recomputeDerived() {
        hpAlpha = if (highPassHz > 1.0f && sampleRate > 0) {
            val rc = (1.0 / (2.0 * PI * highPassHz)).toFloat()
            val dt = 1.0f / sampleRate.toFloat()
            (rc / (rc + dt)).coerceIn(0.0f, 0.9999f)
        } else {
            1.0f
        }
        val neededFrames = (sampleRate * delayMs) / 1000
        if (neededFrames != delayFrames) {
            delayFrames = neededFrames
            delayBuf = if (neededFrames > 0) FloatArray(neededFrames * 2) else FloatArray(0)
            writeIdx = 0
        }
    }

    /** Processes an interleaved mono PCM-16 little-endian [buffer] in-place. */
    fun processPcm16MonoInPlace(buffer: ByteBuffer, byteOffset: Int, byteLength: Int) {
        if (!isEnabled || byteLength < 2) return
        val order = buffer.order()
        buffer.order(ByteOrder.LITTLE_ENDIAN)
        val sampleCount = byteLength / 2
        val useHp = highPassHz > 1.0f
        val useDelay = delayFrames > 0 && delayBuf.size >= delayFrames * 2
        val gain = maxOf(leftGain, rightGain).coerceIn(0.0f, 1.5f) *
            if (diffMix > 0.001f) fallbackFloor.coerceIn(0.25f, 1.0f) else 1.0f

        var pos = byteOffset
        for (i in 0 until sampleCount) {
            var s = buffer.getShort(pos).toFloat() * gain
            if (useHp) {
                val y = hpAlpha * (prevOutL + s - prevInL)
                prevInL = s
                prevOutL = y
                s = y
            }
            if (useDelay) {
                val baseIdx = writeIdx * 2
                val delayed = delayBuf[baseIdx]
                delayBuf[baseIdx] = s
                delayBuf[baseIdx + 1] = s
                writeIdx = (writeIdx + 1) % delayFrames
                s = delayed
            }
            buffer.putShort(pos, s.roundToInt().coerceIn(-32768, 32767).toShort())
            pos += 2
        }
        buffer.order(order)
    }

    /** Processes an interleaved stereo PCM-16 little-endian [buffer] in-place. */
    fun processPcm16InPlace(buffer: ByteBuffer, byteOffset: Int, byteLength: Int) {
        if (!isEnabled || byteLength < 4) return
        val order = buffer.order()
        buffer.order(ByteOrder.LITTLE_ENDIAN)
        val frameCount = byteLength / 4
        val useHp = highPassHz > 1.0f
        val useDelay = delayFrames > 0 && delayBuf.size >= delayFrames * 2
        val useDiff = diffMix > 0.001f

        var pos = byteOffset
        for (i in 0 until frameCount) {
            val inL = buffer.getShort(pos).toFloat()
            val inR = buffer.getShort(pos + 2).toFloat()

            var outL: Float
            var outR: Float
            if (useDiff) {
                val diff = (inL - inR) * 0.5f
                val mono = (inL + inR) * 0.5f
                val base = diff * diffMix + mono * fallbackFloor
                outL = base * leftGain + inL * (1.0f - diffMix) * leftGain
                outR = -base * rightGain + inR * (1.0f - diffMix) * rightGain
            } else {
                outL = inL * leftGain
                outR = inR * rightGain
            }

            if (useHp) {
                val yL = hpAlpha * (prevOutL + outL - prevInL)
                prevInL = outL
                prevOutL = yL
                outL = yL

                val yR = hpAlpha * (prevOutR + outR - prevInR)
                prevInR = outR
                prevOutR = yR
                outR = yR
            }

            if (useDelay) {
                val baseIdx = writeIdx * 2
                val delayedL = delayBuf[baseIdx]
                val delayedR = delayBuf[baseIdx + 1]
                delayBuf[baseIdx] = outL
                delayBuf[baseIdx + 1] = outR
                writeIdx = (writeIdx + 1) % delayFrames
                outL = delayedL
                outR = delayedR
            }

            val sL = outL.roundToInt().coerceIn(-32768, 32767).toShort()
            val sR = outR.roundToInt().coerceIn(-32768, 32767).toShort()
            buffer.putShort(pos, sL)
            buffer.putShort(pos + 2, sR)
            pos += 4
        }
        buffer.order(order)
    }
}
