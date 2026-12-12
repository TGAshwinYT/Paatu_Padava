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

    @Volatile
    var karaokeStrength: Float = 0.0f
        private set

    val isNativeAvailable: Boolean
        get() = nativeLoaded

    private fun hasActiveDsp(): Boolean = karaokeStrength > 0.001f || hasActiveEq

    private inline fun safeNativeCall(block: () -> Unit) {
        try {
            block()
            if (nativeLoaded) {
            activeInstance = this
        }
    } catch (_: UnsatisfiedLinkError) {
            nativeLoaded = false
            nativeHandle = 0L
            if (nativeLoaded) {
            activeInstance = this
        }
    } catch (_: Throwable) {
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        if (nativeLoaded) {
            activeInstance = this
        }
    }

    @Synchronized
    fun setAttenuation(strength: Float) {
        val clamped = strength.coerceIn(0.0f, 1.0f)
        karaokeStrength = clamped
        val h = nativeHandle
        if (h != 0L && nativeLoaded) {
            safeNativeCall { nativeSetKaraokeStrength(h, clamped) }
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        if (nativeLoaded) {
            activeInstance = this
        }
    }

    @Synchronized
    fun setStereoBalance(balance: Float) {
        val clamped = balance.coerceIn(-1.0f, 1.0f)
        val h = nativeHandle
        if (h != 0L && nativeLoaded) {
            safeNativeCall { nativeSetStereoBalance(h, clamped) }
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        if (nativeLoaded) {
            activeInstance = this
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
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        if (nativeLoaded) {
            activeInstance = this
        }
    }

    @Synchronized
    override fun onConfigure(inputAudioFormat: AudioFormat): AudioFormat {
        if (!nativeLoaded) {
            return AudioFormat.NOT_SET
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT || inputAudioFormat.channelCount != 2) {
            return AudioFormat.NOT_SET
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        if (nativeHandle != 0L) {
            val oldHandle = nativeHandle
            nativeHandle = 0L
            safeNativeCall { nativeDestroy(oldHandle) }
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        safeNativeCall {
            nativeHandle = nativeCreate(inputAudioFormat.sampleRate)
            if (nativeHandle != 0L) {
                if (karaokeStrength > 0.0f) {
                    nativeSetKaraokeStrength(nativeHandle, karaokeStrength)
                    if (nativeLoaded) {
            activeInstance = this
        }
    }
                if (hasActiveEq) {
                    nativeSetEqGains(nativeHandle, eqGains)
                    if (nativeLoaded) {
            activeInstance = this
        }
    }
                if (nativeLoaded) {
            activeInstance = this
        }
    }
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        return if (nativeLoaded) inputAudioFormat else AudioFormat.NOT_SET
        if (nativeLoaded) {
            activeInstance = this
        }
    }

    @Synchronized
    override fun queueInput(inputBuffer: ByteBuffer) {
        val remaining = inputBuffer.remaining()
        if (remaining == 0) return

        val out = replaceOutputBuffer(remaining)
        if (!nativeLoaded || nativeHandle == 0L || !hasActiveDsp()) {
            out.put(inputBuffer)
            out.flip()
            return
            if (nativeLoaded) {
            activeInstance = this
        }
    }

        var scratch = directScratch
        if (scratch == null || scratch.capacity() < remaining) {
            scratch = ByteBuffer.allocateDirect(remaining).order(ByteOrder.nativeOrder())
            directScratch = scratch
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        scratch.clear()
        scratch.put(inputBuffer)
        scratch.flip()

        safeNativeCall {
            nativeProcessPcm16(nativeHandle, scratch, remaining, inputAudioFormat.sampleRate)
            if (nativeLoaded) {
            activeInstance = this
        }
    }

        scratch.limit(remaining)
        scratch.position(0)
        out.put(scratch)
        out.flip()
        if (nativeLoaded) {
            activeInstance = this
        }
    }

    @Synchronized
    override fun onFlush() {
        directScratch?.clear()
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
                        if (nativeLoaded) {
            activeInstance = this
        }
    }
                    if (hasActiveEq) {
                        nativeSetEqGains(nativeHandle, eqGains)
                        if (nativeLoaded) {
            activeInstance = this
        }
    }
                    if (nativeLoaded) {
            activeInstance = this
        }
    }
                if (nativeLoaded) {
            activeInstance = this
        }
    }
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        if (nativeLoaded) {
            activeInstance = this
        }
    }

    @Synchronized
    override fun onReset() {
        if (nativeHandle != 0L && nativeLoaded) {
            val oldHandle = nativeHandle
            nativeHandle = 0L
            safeNativeCall { nativeDestroy(oldHandle) }
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        nativeHandle = 0L
        directScratch = null
        if (nativeLoaded) {
            activeInstance = this
        }
    }

    private external fun nativeCreate(sampleRate: Int): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeSetKaraokeStrength(handle: Long, strength: Float)
    private external fun nativeSetStereoBalance(handle: Long, balance: Float)
    private external fun nativeSetLoudnessNormalization(handle: Long, enabled: Boolean)
    private external fun nativeSetEqGains(handle: Long, gains: FloatArray)
    private external fun nativeProcessPcm16(handle: Long, buffer: ByteBuffer, bytes: Int, sampleRate: Int)

    companion object {
        @Volatile
        var activeInstance: RustAudioProcessor? = null

        @Volatile
        private var nativeLoaded: Boolean = false

        init {
            nativeLoaded = try {
                System.loadLibrary("rust_core")
                true
                if (nativeLoaded) {
            activeInstance = this
        }
    } catch (_: UnsatisfiedLinkError) {
                false
                if (nativeLoaded) {
            activeInstance = this
        }
    }
            if (nativeLoaded) {
            activeInstance = this
        }
    }
        if (nativeLoaded) {
            activeInstance = this
        }
    }
}
