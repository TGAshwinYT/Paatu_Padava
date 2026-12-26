package com.tamilgaming.paatupadava

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor.AudioFormat
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

/**
 * Thread-safe ExoPlayer [BaseAudioProcessor] backed by `rust_core::dsp::DspPipeline` via JNI.
 * Falls back cleanly (pass-through) when `librust_core.so` is not bundled or both karaoke & EQ are inactive.
 */
@OptIn(UnstableApi::class)
class RustAudioProcessor : BaseAudioProcessor() {

    private var nativeHandle: Long = 0L
    private var directScratch: ByteBuffer? = null
    private var eqGains: FloatArray = FloatArray(10)
    private var hasActiveEq: Boolean = false
    private val partySurround = PartySurroundProcessor()

    @Volatile
    var karaokeStrength: Float = 0.0f
        private set

    val isNativeAvailable: Boolean
        get() = nativeLoaded

    private fun hasActiveDsp(): Boolean =
        karaokeStrength > 0.001f || hasActiveEq || partySurround.isEnabled

    @Synchronized
    fun setPartySurround(
        enabled: Boolean,
        leftGain: Float,
        rightGain: Float,
        diffMix: Float,
        fallbackFloor: Float,
        highPassHz: Int,
        delayMs: Int,
    ) {
        val sr = if (inputAudioFormat.sampleRate > 0) inputAudioFormat.sampleRate else 48000
        partySurround.configure(
            enabled = enabled,
            leftGain = leftGain,
            rightGain = rightGain,
            diffMix = diffMix,
            fallbackFloor = fallbackFloor,
            highPassHz = highPassHz,
            delayMs = delayMs,
            sampleRate = sr,
        )
    }

    private inline fun safeNativeCall(block: () -> Unit) {
        try {
            block()
        } catch (_: UnsatisfiedLinkError) {
            nativeLoaded = false
            nativeHandle = 0L
        } catch (_: Throwable) {
        }
    }

    @Synchronized
    fun setAttenuation(strength: Float) {
        val clamped = strength.coerceIn(0.0f, 1.0f)
        karaokeStrength = clamped
        val h = nativeHandle
        if (h != 0L && nativeLoaded) {
            safeNativeCall { nativeSetKaraokeStrength(h, clamped) }
        }
    }

    @Synchronized
    fun setLoudnessNormalization(enabled: Boolean) {
        val h = nativeHandle
        if (h != 0L && nativeLoaded) {
            safeNativeCall { nativeSetLoudnessNormalization(h, enabled) }
        }
    }

    @Synchronized
    fun setEqGains(gainsDb: FloatArray) {
        eqGains = gainsDb.copyOf()
        hasActiveEq = eqGains.any { abs(it) > 0.01f }
        val h = nativeHandle
        if (h != 0L && nativeLoaded) {
            safeNativeCall { nativeSetEqGains(h, eqGains) }
        }
    }

    @Synchronized
    override fun onConfigure(inputAudioFormat: AudioFormat): AudioFormat {
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT ||
            (inputAudioFormat.channelCount != 1 && inputAudioFormat.channelCount != 2)
        ) {
            return AudioFormat.NOT_SET
        }
        partySurround.onSampleRateChanged(inputAudioFormat.sampleRate)
        if (nativeLoaded && inputAudioFormat.channelCount == 2) {
            if (nativeHandle != 0L) {
                val oldHandle = nativeHandle
                nativeHandle = 0L
                safeNativeCall { nativeDestroy(oldHandle) }
            }
            safeNativeCall {
                nativeHandle = nativeCreate(inputAudioFormat.sampleRate)
                if (nativeHandle != 0L) {
                    if (karaokeStrength > 0.0f) {
                        nativeSetKaraokeStrength(nativeHandle, karaokeStrength)
                    }
                    if (hasActiveEq) {
                        nativeSetEqGains(nativeHandle, eqGains)
                    }
                }
            }
        }
        return inputAudioFormat
    }

    @Synchronized
    override fun queueInput(inputBuffer: ByteBuffer) {
        val remaining = inputBuffer.remaining()
        if (remaining == 0) return

        val out = replaceOutputBuffer(remaining)
        if (!hasActiveDsp()) {
            out.put(inputBuffer)
            out.flip()
            return
        }

        val runNative = nativeLoaded &&
            nativeHandle != 0L &&
            inputAudioFormat.channelCount == 2 &&
            (karaokeStrength > 0.001f || hasActiveEq)
        if (runNative) {
            var scratch = directScratch
            if (scratch == null || scratch.capacity() < remaining) {
                scratch = ByteBuffer.allocateDirect(remaining).order(ByteOrder.nativeOrder())
                directScratch = scratch
            }
            scratch.clear()
            scratch.put(inputBuffer)
            scratch.flip()

            safeNativeCall {
                nativeProcessPcm16(nativeHandle, scratch, remaining, inputAudioFormat.sampleRate)
            }

            scratch.limit(remaining)
            scratch.position(0)
            out.put(scratch)
        } else {
            out.put(inputBuffer)
        }

        if (partySurround.isEnabled) {
            if (inputAudioFormat.channelCount == 1) {
                partySurround.processPcm16MonoInPlace(out, 0, remaining)
            } else {
                partySurround.processPcm16InPlace(out, 0, remaining)
            }
        }
        out.flip()
    }

    @Synchronized
    override fun onFlush() {
        directScratch?.clear()
        partySurround.clearState()
        if (!nativeLoaded || nativeHandle == 0L) return
        val oldHandle = nativeHandle
        nativeHandle = 0L
        safeNativeCall {
            nativeDestroy(oldHandle)
            val sr = inputAudioFormat.sampleRate
            if (sr > 0) {
                nativeHandle = nativeCreate(sr)
                if (nativeHandle != 0L) {
                    if (karaokeStrength > 0.0f) {
                        nativeSetKaraokeStrength(nativeHandle, karaokeStrength)
                    }
                    if (hasActiveEq) {
                        nativeSetEqGains(nativeHandle, eqGains)
                    }
                }
            }
        }
    }

    @Synchronized
    override fun onReset() {
        if (nativeHandle != 0L && nativeLoaded) {
            val oldHandle = nativeHandle
            nativeHandle = 0L
            safeNativeCall { nativeDestroy(oldHandle) }
        }
        nativeHandle = 0L
        directScratch = null
        partySurround.clearState()
    }

    private external fun nativeCreate(sampleRate: Int): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeSetKaraokeStrength(handle: Long, strength: Float)
    private external fun nativeSetLoudnessNormalization(handle: Long, enabled: Boolean)
    private external fun nativeSetEqGains(handle: Long, gains: FloatArray)
    private external fun nativeProcessPcm16(handle: Long, buffer: ByteBuffer, bytes: Int, sampleRate: Int)

    companion object {
        @Volatile
        private var nativeLoaded: Boolean = false

        init {
            nativeLoaded = try {
                System.loadLibrary("rust_core")
                true
            } catch (_: UnsatisfiedLinkError) {
                false
            }
        }
    }
}
