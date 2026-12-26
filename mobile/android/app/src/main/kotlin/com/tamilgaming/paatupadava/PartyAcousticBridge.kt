package com.tamilgaming.paatupadava

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

/**
 * Native Android acoustic calibration & precision timed-start bridge for
 * PartySync Same Room mode (`com.tamilgaming.paatupadava/party_acoustic`).
 */
class PartyAcousticBridge(private val context: Context) {
    private var activity: Activity? = null
    private var pendingMicResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val timerExecutor = Executors.newSingleThreadScheduledExecutor()
    private var scheduledFuture: ScheduledFuture<*>? = null
    private var pendingStartResult: MethodChannel.Result? = null
    private val trackLock = Any()
    private var activeTrack: AudioTrack? = null

    companion object {
        const val MIC_PERMISSION_REQUEST_CODE = 1003
    }

    fun attachActivity(act: Activity) {
        activity = act
    }

    fun detachActivity(act: Activity) {
        if (activity === act) {
            pendingMicResult?.success(false)
            pendingMicResult = null
            activity = null
        }
    }

    fun onPermissionResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (requestCode != MIC_PERMISSION_REQUEST_CODE) return
        val idx = permissions.indexOf(Manifest.permission.RECORD_AUDIO)
        val granted = idx >= 0 &&
            idx < grantResults.size &&
            grantResults[idx] == PackageManager.PERMISSION_GRANTED
        pendingMicResult?.success(granted)
        pendingMicResult = null
    }

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasMicPermission" -> result.success(hasMicPermission())
            "requestMicPermission" -> requestMicPermission(result)
            "playChirp" -> {
                val samples = call.argument<List<Double>>("samples")
                val sampleRate = (call.argument<Int>("sampleRate") ?: 48000).coerceIn(8000, 48000)
                if (samples == null || samples.isEmpty()) {
                    result.error("INVALID_ARGS", "samples must be non-empty", null)
                    return
                }
                playChirp(samples, sampleRate, result)
            }
            "recordChirpWindow" -> {
                val durationMs = (call.argument<Int>("durationMs") ?: 600).coerceIn(100, 2000)
                val sampleRate = (call.argument<Int>("sampleRate") ?: 48000).coerceIn(8000, 48000)
                recordChirpWindow(durationMs, sampleRate, result)
            }
            "scheduleNativeStart" -> {
                val delayMs = (call.argument<Number>("delayMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                scheduleNativeStart(delayMs, result)
            }
            "cancelScheduledStart" -> {
                cancelPendingStart()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun hasMicPermission(): Boolean {
        return context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun requestMicPermission(result: MethodChannel.Result) {
        if (hasMicPermission()) {
            result.success(true)
            return
        }
        val act = activity
        if (act == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            result.success(false)
            return
        }
        pendingMicResult?.success(false)
        pendingMicResult = result
        act.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), MIC_PERMISSION_REQUEST_CODE)
    }

    private fun playChirp(samples: List<Double>, sampleRate: Int, result: MethodChannel.Result) {
        if (disposed) {
            result.error("DISPOSED", "Bridge disposed", null)
            return
        }
        ioExecutor.execute {
            try {
                val pcm = ShortArray(samples.size) { i ->
                    (samples[i].coerceIn(-1.0, 1.0) * 32767.0).roundToInt().toShort()
                }
                val bufferBytes = pcm.size * 2
                var createdTrack: AudioTrack? = null
                try {
                    val track = AudioTrack.Builder()
                        .setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_MEDIA)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                                .build()
                        )
                        .setAudioFormat(
                            AudioFormat.Builder()
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setSampleRate(sampleRate)
                                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                                .build()
                        )
                        .setBufferSizeInBytes(bufferBytes)
                        .setTransferMode(AudioTrack.MODE_STATIC)
                        .build()
                    createdTrack = track
                    track.write(pcm, 0, pcm.size)
                    val playedAtEpochMs = System.currentTimeMillis()
                    val elapsedNanos = SystemClock.elapsedRealtimeNanos()
                    synchronized(trackLock) {
                        activeTrack?.release()
                        activeTrack = null
                        track.play()
                        activeTrack = track
                    }
                    if (!disposed) {
                        mainHandler.post {
                            result.success(
                                mapOf(
                                    "playedAtEpochMs" to playedAtEpochMs,
                                    "elapsedNanos" to elapsedNanos,
                                )
                            )
                        }
                    }
                } catch (e: Exception) {
                    synchronized(trackLock) {
                        if (createdTrack != null && activeTrack !== createdTrack) {
                            createdTrack.release()
                        }
                    }
                    throw e
                }
            } catch (e: Exception) {
                if (!disposed) {
                    mainHandler.post {
                        result.error("CHIRP_PLAY_ERROR", e.message, null)
                    }
                }
            }
        }
    }

    private fun recordChirpWindow(durationMs: Int, sampleRate: Int, result: MethodChannel.Result) {
        if (disposed) {
            result.error("DISPOSED", "Bridge disposed", null)
            return
        }
        if (!hasMicPermission()) {
            result.error("PERMISSION_DENIED", "RECORD_AUDIO permission required", null)
            return
        }
        ioExecutor.execute {
            var recorder: AudioRecord? = null
            try {
                val targetSamples = (sampleRate * durationMs) / 1000
                val minBuf = AudioRecord.getMinBufferSize(
                    sampleRate,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT
                )
                val bufSize = maxOf(if (minBuf > 0) minBuf else 0, targetSamples * 2)
                val preferredSource = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    MediaRecorder.AudioSource.UNPROCESSED
                } else {
                    MediaRecorder.AudioSource.MIC
                }
                recorder = AudioRecord(
                    preferredSource,
                    sampleRate,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    bufSize
                )
                if (recorder.state != AudioRecord.STATE_INITIALIZED &&
                    preferredSource != MediaRecorder.AudioSource.MIC
                ) {
                    recorder.release()
                    recorder = AudioRecord(
                        MediaRecorder.AudioSource.MIC,
                        sampleRate,
                        AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT,
                        bufSize
                    )
                }
                if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                    if (!disposed) {
                        mainHandler.post {
                            result.error("CHIRP_RECORD_INIT_FAILED", "AudioRecord failed to initialize", null)
                        }
                    }
                    return@execute
                }
                val raw = ShortArray(targetSamples)
                val startedAtEpochMs = System.currentTimeMillis()
                val startedAtElapsedNanos = SystemClock.elapsedRealtimeNanos()
                recorder.startRecording()
                var offset = 0
                while (offset < targetSamples && !disposed && !Thread.currentThread().isInterrupted) {
                    val read = recorder.read(raw, offset, targetSamples - offset)
                    if (read <= 0) break
                    offset += read
                }
                val samples = DoubleArray(offset) { i -> raw[i] / 32768.0 }
                if (!disposed) {
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "samples" to samples.toList(),
                                "sampleRate" to sampleRate,
                                "startedAtEpochMs" to startedAtEpochMs,
                                "startedAtElapsedNanos" to startedAtElapsedNanos,
                            )
                        )
                    }
                }
            } catch (e: Exception) {
                if (!disposed) {
                    mainHandler.post {
                        result.error("CHIRP_RECORD_ERROR", e.message, null)
                    }
                }
            } finally {
                try {
                    recorder?.stop()
                } catch (_: Exception) {}
                recorder?.release()
            }
        }
    }

    private fun cancelPendingStart() {
        scheduledFuture?.cancel(false)
        scheduledFuture = null
        pendingStartResult?.success(null)
        pendingStartResult = null
    }

    private fun scheduleNativeStart(delayMs: Long, result: MethodChannel.Result) {
        if (disposed) {
            result.success(null)
            return
        }
        cancelPendingStart()
        pendingStartResult = result
        val targetNanos = SystemClock.elapsedRealtimeNanos() + delayMs * 1_000_000L
        scheduledFuture = timerExecutor.schedule({
            val actualNanos = SystemClock.elapsedRealtimeNanos()
            val actualEpochMs = System.currentTimeMillis()
            val jitterMs = (actualNanos - targetNanos) / 1_000_000.0
            mainHandler.post {
                if (pendingStartResult === result) {
                    pendingStartResult = null
                    scheduledFuture = null
                    result.success(
                        mapOf(
                            "actualEpochMs" to actualEpochMs,
                            "jitterMs" to jitterMs,
                        )
                    )
                }
            }
        }, delayMs, TimeUnit.MILLISECONDS)
    }

    @Volatile
    private var disposed = false

    fun dispose() {
        disposed = true
        cancelPendingStart()
        pendingMicResult?.success(false)
        pendingMicResult = null
        synchronized(trackLock) {
            activeTrack?.release()
            activeTrack = null
        }
        ioExecutor.shutdownNow()
        timerExecutor.shutdownNow()
    }
}
