package com.tamilgaming.paatupadava

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.audiofx.AudioEffect
import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.media.audiofx.Virtualizer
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
    private var currentVocalAttenuation: Double = 0.0
    private val rustAudioProcessor: RustAudioProcessor? = try {
        val proc = RustAudioProcessor()
        if (proc.isNativeAvailable) {
            KaraokeDsp.getInstance().setRustProcessor(proc)
            proc
        } else {
            null
        }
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
                val balance = call.argument<Number>("balance")?.toDouble() ?: 0.0
                result.success(applyStereoBalance(balance))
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
            "getDspStatus" -> {
                val karaokeStatus = KaraokeDsp.getInstance().getDspStatus()
                val karaokeAttached = (karaokeStatus["attached"] as? Boolean) == true
                val isRustDsp = rustAudioProcessor != null && karaokeAttached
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
                    equalizer?.let { eq ->
                        if (band >= 0 && band < eq.numberOfBands) {
                            val range = eq.bandLevelRange
                            val clamped = level.coerceIn(range[0].toInt(), range[1].toInt()).toShort()
                            eq.setBandLevel(band.toShort(), clamped)
                            eq.enabled = true
                        }
                    }
                    result.success(true)
                } catch (_: Exception) {
                    result.success(false)
                }
            }
            "setBassBoostStrength" -> {
                val strength = (call.argument<Number>("strength")?.toInt() ?: 0).coerceIn(0, 1000)
                try {
                    bassBoost?.let { bb ->
                        if (bb.strengthSupported) {
                            bb.setStrength(strength.toShort())
                            bb.enabled = strength > 0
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
                    virtualizer?.let { vz ->
                        if (vz.strengthSupported) {
                            vz.setStrength(strength.toShort())
                            vz.enabled = strength > 0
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

    private fun attachToSession(newSessionId: Int) {
        if (newSessionId == 0) {
            release()
            return
        }
        if (newSessionId == sessionId && equalizer != null) {
            return
        }
        release()
        sessionId = newSessionId

        try {
            equalizer = Equalizer(0, newSessionId).apply { enabled = true }
        } catch (_: Exception) {
            equalizer = null
        }

        try {
            bassBoost = BassBoost(0, newSessionId)
        } catch (_: Exception) {
            bassBoost = null
        }

        try {
            virtualizer = Virtualizer(0, newSessionId)
        } catch (_: Exception) {
            virtualizer = null
        }
    }

    private fun applyStereoBalance(balance: Double): Boolean {
        val clamped = balance.coerceIn(-1.0, 1.0)
        val balanceDb = (clamped * 24.0).toFloat()
        // Preserve active route gating & make-up gain so legacy calls never defeat headphone-only mode.
        EarBalanceState.setState(
            appContext,
            balanceDb,
            EarBalanceState.getTargetMakeupDb(),
            EarBalanceState.isMonoEnabled(),
            EarBalanceState.getActiveRouteType()
        )
        return true
    }

    fun release() {
        sessionId = 0
        try { equalizer?.release() } catch (_: Exception) {}
        try { bassBoost?.release() } catch (_: Exception) {}
        try { virtualizer?.release() } catch (_: Exception) {}
        equalizer = null
        bassBoost = null
        virtualizer = null
    }
}
