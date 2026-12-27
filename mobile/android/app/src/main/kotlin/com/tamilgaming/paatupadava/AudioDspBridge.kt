package com.tamilgaming.paatupadava

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.audiofx.AudioEffect
import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.media.audiofx.Virtualizer
import android.os.Handler
import android.os.Looper
import com.ryanheise.just_audio.EarBalanceState
import com.ryanheise.just_audio.KaraokeDsp
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Process-wide Native Android DSP & Stereo L/R Earbud Balance bridge for `com.tamilgaming.paatupadava/equalizer`.
 * Held at Application scope so Equalizer/BassBoost/Virtualizer and `RustAudioProcessor` survive
 * Activity recreation while background audio continues playing.
 */
class AudioDspBridge private constructor(private val appContext: Context) {
    private var activityRef: WeakReference<Activity>? = null
    private var sessionId: Int = 0
    private var equalizer: Equalizer? = null
    private var bassBoost: BassBoost? = null
    private var virtualizer: Virtualizer? = null
    private val cachedBandLevels = mutableMapOf<Int, Short>()
    private var cachedBassStrength: Short? = null
    private var cachedVirtualizerStrength: Short? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingReleaseRunnable: Runnable? = null
    private var outgoingEqualizer: Equalizer? = null
    private var outgoingBassBoost: BassBoost? = null
    private var outgoingVirtualizer: Virtualizer? = null
    private var currentVocalAttenuation: Double = 0.0
    private val rustAudioProcessor: RustAudioProcessor? = try {
        val proc = RustAudioProcessor()
        KaraokeDsp.getInstance().setRustProcessor(proc)
        proc
    } catch (_: Throwable) {
        null
    }

    companion object {
        @Volatile
        private var instance: AudioDspBridge? = null

        fun getInstance(context: Context): AudioDspBridge {
            val existing = instance
            if (existing != null) return existing
            return synchronized(this) {
                instance ?: AudioDspBridge(context.applicationContext).also { instance = it }
            }
        }
    }

    fun attachActivity(activity: Activity) {
        activityRef = WeakReference(activity)
    }

    fun detachActivity(activity: Activity) {
        if (activityRef?.get() === activity) {
            activityRef = null
        }
    }

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "setAudioSessionId" -> {
                val sid = call.argument<Number>("sessionId")?.toInt() ?: 0
                attachToSession(sid)
                result.success(true)
            }
            "setStereoBalance" -> {
                // Legacy path disabled; Ear Balance uses setEarBalance with route gating.
                result.success(false)
            }
            "setPartySurround" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                val leftGain = (call.argument<Number>("leftGain")?.toDouble() ?: 1.0).toFloat()
                val rightGain = (call.argument<Number>("rightGain")?.toDouble() ?: 1.0).toFloat()
                val diffMix = (call.argument<Number>("diffMix")?.toDouble() ?: 0.0).toFloat()
                val fallbackFloor = (call.argument<Number>("fallbackFloor")?.toDouble() ?: 0.0).toFloat()
                val highPassHz = call.argument<Number>("highPassHz")?.toInt() ?: 0
                val delayMs = call.argument<Number>("delayMs")?.toInt() ?: 0
                rustAudioProcessor?.setPartySurround(
                    enabled = enabled,
                    leftGain = leftGain,
                    rightGain = rightGain,
                    diffMix = diffMix,
                    fallbackFloor = fallbackFloor,
                    highPassHz = highPassHz,
                    delayMs = delayMs,
                )
                result.success(rustAudioProcessor != null)
            }
            "setEarBalance" -> {
                val balanceDb = (call.argument<Number>("balanceDb")?.toDouble() ?: 0.0).toFloat()
                val makeupDb = (call.argument<Number>("makeupDb")?.toDouble() ?: 0.0).toFloat()
                val mono = call.argument<Boolean>("mono") ?: false
                val routeType = call.argument<String>("routeType") ?: "speaker"
                EarBalanceState.setState(
                    appContext,
                    balanceDb,
                    makeupDb,
                    mono,
                    routeType
                )
                result.success(true)
            }
            "isDspAvailable" -> {
                result.success(rustAudioProcessor != null && rustAudioProcessor.isNativeAvailable)
            }
            "getDspStatus" -> {
                val karaokeStatus = KaraokeDsp.getInstance().getDspStatus()
                val karaokeAttached = (karaokeStatus["attached"] as? Boolean) == true
                val isRustDsp = rustAudioProcessor != null && rustAudioProcessor.isNativeAvailable && karaokeAttached
                val earBalActive = EarBalanceState.getActiveRouteType() == "headphones" &&
                    (EarBalanceState.getTargetBalanceDb() != 0.0f ||
                        EarBalanceState.getTargetMakeupDb() != 0.0f ||
                        EarBalanceState.isMonoEnabled())
                val effectiveBalance = if (earBalActive) {
                    (EarBalanceState.getTargetBalanceDb() / 24.0).coerceIn(-1.0, 1.0)
                } else {
                    0.0
                }
                result.success(
                    mapOf(
                        "attached" to (karaokeAttached || earBalActive || (sessionId != 0 && equalizer != null)),
                        "active" to (earBalActive || currentVocalAttenuation > 0.0),
                        "attenuation" to currentVocalAttenuation,
                        "stereoBalance" to effectiveBalance,
                        "stereoBalanceSupported" to true,
                        "bassBoostSupported" to (bassBoost?.strengthSupported == true),
                        "virtualizerSupported" to (virtualizer?.strengthSupported == true),
                        "mode" to when {
                            isRustDsp -> "rust_dsp_pipeline"
                            karaokeAttached -> (karaokeStatus["mode"] ?: "exo_center_cancellation")
                            earBalActive -> "ear_balance_processor"
                            else -> "legacy_eq"
                        },
                        "channelCount" to 2
                    )
                )
            }
            "getBandCount" -> {
                val bands = try {
                    equalizer?.numberOfBands?.toInt() ?: 5
                } catch (_: Exception) {
                    5
                }
                result.success(bands)
            }
            "setBandLevel" -> {
                val band = call.argument<Number>("band")?.toInt() ?: 0
                val level = call.argument<Number>("level")?.toInt() ?: 0
                try {
                    val clampedLevel = level.toShort()
                    cachedBandLevels[band] = clampedLevel
                    equalizer?.let { eq ->
                        if (band >= 0 && band < eq.numberOfBands) {
                            val range = eq.bandLevelRange
                            val clamped = level.coerceIn(range[0].toInt(), range[1].toInt()).toShort()
                            cachedBandLevels[band] = clamped
                            eq.setBandLevel(band.toShort(), clamped)
                            if (!eq.enabled) eq.enabled = true
                        }
                    }
                    result.success(true)
                } catch (_: Exception) {
                    result.success(false)
                }
            }
            "setAllBands" -> {
                val levels = call.argument<List<Number>>("levels")
                if (levels == null) {
                    result.success(false)
                    return
                }
                try {
                    for (i in levels.indices) {
                        cachedBandLevels[i] = levels[i].toInt().toShort()
                    }
                    equalizer?.let { eq ->
                        val range = eq.bandLevelRange
                        val numBands = eq.numberOfBands.toInt()
                        for (i in 0 until minOf(levels.size, numBands)) {
                            val clamped = levels[i].toInt().coerceIn(range[0].toInt(), range[1].toInt()).toShort()
                            cachedBandLevels[i] = clamped
                            eq.setBandLevel(i.toShort(), clamped)
                        }
                        if (!eq.enabled) eq.enabled = true
                    }
                    result.success(true)
                } catch (_: Exception) {
                    result.success(false)
                }
            }
            "setBassBoostStrength" -> {
                val strength = (call.argument<Number>("strength")?.toInt() ?: 0).coerceIn(0, 1000)
                try {
                    val s = strength.toShort()
                    val changed = cachedBassStrength != s
                    cachedBassStrength = s
                    bassBoost?.let { bb ->
                        if (bb.strengthSupported) {
                            val wantEnabled = strength > 0
                            if (changed) bb.setStrength(s)
                            if (bb.enabled != wantEnabled) bb.enabled = wantEnabled
                        }
                    }
                    result.success(true)
                } catch (_: Exception) {
                    result.success(false)
                }
            }
            "setVirtualizerStrength" -> {
                val strength = (call.argument<Number>("strength")?.toInt() ?: 0).coerceIn(0, 1000)
                try {
                    val s = strength.toShort()
                    val changed = cachedVirtualizerStrength != s
                    cachedVirtualizerStrength = s
                    virtualizer?.let { vz ->
                        if (vz.strengthSupported) {
                            val wantEnabled = strength > 0
                            if (changed) vz.setStrength(s)
                            if (vz.enabled != wantEnabled) vz.enabled = wantEnabled
                        }
                    }
                    result.success(true)
                } catch (_: Exception) {
                    result.success(false)
                }
            }
            "setVocalCancellation" -> {
                val attenuation = (call.argument<Number>("attenuation")?.toDouble() ?: 0.0).coerceIn(0.0, 1.0)
                currentVocalAttenuation = attenuation
                rustAudioProcessor?.setAttenuation(attenuation.toFloat())
                KaraokeDsp.getInstance().setAttenuation(attenuation.toFloat())
                result.success(true)
            }
            "openSystemEqualizer" -> {
                val act = activityRef?.get()?.takeIf { !it.isFinishing && !it.isDestroyed }
                if (sessionId == 0 || act == null) {
                    result.success(false)
                    return
                }
                try {
                    val intent = Intent(AudioEffect.ACTION_DISPLAY_AUDIO_EFFECT_CONTROL_PANEL).apply {
                        putExtra(AudioEffect.EXTRA_AUDIO_SESSION, sessionId)
                        putExtra(AudioEffect.EXTRA_PACKAGE_NAME, act.packageName)
                        putExtra(AudioEffect.EXTRA_CONTENT_TYPE, AudioEffect.CONTENT_TYPE_MUSIC)
                    }
                    if (intent.resolveActivity(act.packageManager) != null) {
                        act.startActivityForResult(intent, 1009)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                } catch (_: Exception) {
                    result.success(false)
                }
            }
            "release" -> {
                release()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun releaseOutgoingEffects() {
        pendingReleaseRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingReleaseRunnable = null
        try { outgoingEqualizer?.release() } catch (_: Exception) {}
        try { outgoingBassBoost?.release() } catch (_: Exception) {}
        try { outgoingVirtualizer?.release() } catch (_: Exception) {}
        outgoingEqualizer = null
        outgoingBassBoost = null
        outgoingVirtualizer = null
    }

    private fun attachToSession(newSessionId: Int) {
        if (newSessionId == 0) {
            release()
            return
        }
        if (newSessionId == sessionId && equalizer != null && bassBoost != null && virtualizer != null) {
            return
        }

        if (newSessionId == sessionId) {
            // Retry only missing effects on the same session without tearing down active ones.
            if (equalizer == null) {
                equalizer = createConfiguredEqualizer(newSessionId)
            }
            if (bassBoost == null) {
                bassBoost = createConfiguredBassBoost(newSessionId)
            }
            if (virtualizer == null) {
                virtualizer = createConfiguredVirtualizer(newSessionId)
            }
            return
        }

        // Release any older outgoing effects, then keep the immediately-previous session's FX
        // alive across the crossfade window (15s) before releasing.
        releaseOutgoingEffects()
        outgoingEqualizer = equalizer
        outgoingBassBoost = bassBoost
        outgoingVirtualizer = virtualizer

        sessionId = newSessionId
        equalizer = createConfiguredEqualizer(newSessionId)
        bassBoost = createConfiguredBassBoost(newSessionId)
        virtualizer = createConfiguredVirtualizer(newSessionId)

        if (outgoingEqualizer != null || outgoingBassBoost != null || outgoingVirtualizer != null) {
            val cleanup = Runnable { releaseOutgoingEffects() }
            pendingReleaseRunnable = cleanup
            mainHandler.postDelayed(cleanup, 15_000L)
        }
    }

    private fun createConfiguredEqualizer(sid: Int): Equalizer? = try {
        Equalizer(0, sid).apply {
            for ((band, level) in cachedBandLevels) {
                if (band >= 0 && band < numberOfBands) {
                    setBandLevel(band.toShort(), level)
                }
            }
            enabled = true
        }
    } catch (_: Exception) {
        null
    }

    private fun createConfiguredBassBoost(sid: Int): BassBoost? = try {
        BassBoost(0, sid).apply {
            val s = cachedBassStrength
            if (s != null && strengthSupported) {
                setStrength(s)
                enabled = s > 0
            }
        }
    } catch (_: Exception) {
        null
    }

    private fun createConfiguredVirtualizer(sid: Int): Virtualizer? = try {
        Virtualizer(0, sid).apply {
            val s = cachedVirtualizerStrength
            if (s != null && strengthSupported) {
                setStrength(s)
                enabled = s > 0
            }
        }
    } catch (_: Exception) {
        null
    }

    fun release() {
        releaseOutgoingEffects()
        sessionId = 0
        try { equalizer?.release() } catch (_: Exception) {}
        try { bassBoost?.release() } catch (_: Exception) {}
        try { virtualizer?.release() } catch (_: Exception) {}
        equalizer = null
        bassBoost = null
        virtualizer = null
    }
}
