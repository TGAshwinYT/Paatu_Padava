package com.tamilgaming.paatupadava

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor.AudioFormat
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Zero-allocation ExoPlayer [BaseAudioProcessor] backed by `rust_core::dsp::DspPipeline` via JNI.
 * Falls back cleanly (pass-through) when `librust_core.so` is not bundled or attenuation == 0.
 */
@OptIn(UnstableApi::class)
class RustAudioProcessor : BaseAudioProcessor() {

    private var nativeHandle: Long = 0L
    private var directScratch: ByteBuffer? = null

    @Volatile
    var karaokeStrength: Float = 0.0f
        private set

    val isNativeAvailable: Boolean
        get() = nativeLoaded

    fun setAttenuation(strength: Float) {
        val clamped = strength.coerceIn(0.0f, 1.0f)
        karaokeStrength = clamped
        val h = nativeHandle
        if (h != 0L && nativeLoaded) {
            nativeSetKaraokeStrength(h, clamped)
        }
    }

    fun setEqGains(gainsDb: FloatArray) {
        val h = nativeHandle
        if (h != 0L && nativeLoaded) {
            nativeSetEqGains(h, gainsDb)
        }
    }

    override fun onConfigure(inputAudioFormat: AudioFormat): AudioFormat {
        if (!nativeLoaded) {
            return AudioFormat.NOT_SET
        }
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT || inputAudioFormat.channelCount != 2) {
            return AudioFormat.NOT_SET
        }
        if (nativeHandle != 0L) {
            nativeDestroy(nativeHandle)
            nativeHandle = 0L
        }
        nativeHandle = nativeCreate(inputAudioFormat.sampleRate)
        if (nativeHandle != 0L && karaokeStrength > 0.0f) {
            nativeSetKaraokeStrength(nativeHandle, karaokeStrength)
        }
        return inputAudioFormat
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val remaining = inputBuffer.remaining()
        if (remaining == 0) return

        val out = replaceOutputBuffer(remaining)
        if (!nativeLoaded || nativeHandle == 0L || karaokeStrength <= 0.0f) {
            out.put(inputBuffer)
            out.flip()
            return
        }

        var scratch = directScratch
        if (scratch == null || scratch.capacity() < remaining) {
            scratch = ByteBuffer.allocateDirect(remaining).order(ByteOrder.nativeOrder())
            directScratch = scratch
        }
        scratch.clear()
        scratch.put(inputBuffer)
        scratch.flip()

        nativeProcessPcm16(nativeHandle, scratch, remaining, inputAudioFormat.sampleRate)

        scratch.limit(remaining)
        scratch.position(0)
        out.put(scratch)
        out.flip()
    }

    override fun onReset() {
        if (nativeHandle != 0L && nativeLoaded) {
            nativeDestroy(nativeHandle)
        }
        nativeHandle = 0L
        directScratch = null
    }

    private external fun nativeCreate(sampleRate: Int): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeSetKaraokeStrength(handle: Long, strength: Float)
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
