package com.tamilgaming.paatupadava

import android.app.Activity
import android.content.Intent
import android.media.audiofx.AudioEffect
import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.media.audiofx.Virtualizer
import com.ryanheise.just_audio.EarBalanceState
import com.ryanheise.just_audio.KaraokeDsp
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

/**
 * Native Android DSP & Stereo L/R Earbud Balance bridge for `com.tamilgaming.paatupadava/equalizer`.
 * Ear Balance & Mono downmix run inside per-sink `EarBalanceAudioProcessor` instances via `EarBalanceState`.
 */
class AudioDspBridge(private val activity: Activity) {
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

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "setAudioSessionId" -> {
                val sid = call.argument<Int>("sessionId") ?: 0
                attachToSession(sid)
                result.success(true)
            }
            "setStereoBalance" -> {
                val balance = call.argument<Double>("balance") ?: 0.0
                result.success(applyStereoBalance(balance))
            }
            "setEarBalance" -> {
                val balanceDb = (call.argument<Double>("balanceDb") ?: 0.0).toFloat()
                val makeupDb = (call.argument<Double>("makeupDb") ?: 0.0).toFloat()
                val mono = call.argument<Boolean>("mono") ?: false
                val routeType = call.argument<String>("routeType") ?: "speaker"
                EarBalanceState.setState(
                    activity.applicationContext,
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
                val band = call.argument<Int>("band") ?: 0
                val level = call.argument<Int>("level") ?: 0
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
                val strength = (call.argument<Int>("strength") ?: 0).coerceIn(0, 1000)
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
                val strength = (call.argument<Int>("strength") ?: 0).coerceIn(0, 1000)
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
                val attenuation = (call.argument<Double>("attenuation") ?: 0.0).coerceIn(0.0, 1.0)
                currentVocalAttenuation = attenuation
                rustAudioProcessor?.setAttenuation(attenuation.toFloat())
                KaraokeDsp.getInstance().setAttenuation(attenuation.toFloat())
                result.success(true)
            }
            "openSystemEqualizer" -> {
                if (sessionId == 0) {
                    result.success(false)
                    return
                }
                try {
                    val intent = Intent(AudioEffect.ACTION_DISPLAY_AUDIO_EFFECT_CONTROL_PANEL).apply {
                        putExtra(AudioEffect.EXTRA_AUDIO_SESSION, sessionId)
                        putExtra(AudioEffect.EXTRA_PACKAGE_NAME, activity.packageName)
                        putExtra(AudioEffect.EXTRA_CONTENT_TYPE, AudioEffect.CONTENT_TYPE_MUSIC)
                    }
                    if (intent.resolveActivity(activity.packageManager) != null) {
                        activity.startActivityForResult(intent, 1009)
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
        val routeType = if (clamped != 0.0) "headphones" else "speaker"
        EarBalanceState.setState(
            activity.applicationContext,
            balanceDb,
            0.0f,
            EarBalanceState.isMonoEnabled(),
            routeType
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
