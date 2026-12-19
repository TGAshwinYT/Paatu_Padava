package com.ryanheise.just_audio;

import android.content.Context;
import android.content.SharedPreferences;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.os.Build;

/**
 * Process-wide thread-safe state holder for per-sink [EarBalanceAudioProcessor] instances.
 *
 * Sign convention:
 * - balanceDb > 0.0: Favor Right (attenuate Left by -balanceDb)
 * - balanceDb < 0.0: Favor Left (attenuate Right by +balanceDb)
 * - makeupGainDb (0.0..3.0): Symmetric gain applied to both ears before the limiter.
 */
public final class EarBalanceState {
    private static final String PREFS_NAME = "paatu_ear_balance_prefs";
    private static final String KEY_BALANCE_DB = "balance_db";
    private static final String KEY_MAKEUP_DB = "makeup_db";
    private static final String KEY_MONO = "mono_enabled";
    private static final String KEY_ROUTE_TYPE = "route_type";

    public static final float MIN_BALANCE_DB = -24.0f;
    public static final float MAX_BALANCE_DB = 24.0f;
    public static final float MAX_MAKEUP_DB = 3.0f;

    /** Immutable snapshot read atomically by audio threads with zero allocation. */
    public static final class Snapshot {
        public final float leftGain;
        public final float rightGain;
        public final boolean mono;
        public final boolean isNeutral;
        public final String routeType;
        public final float balanceDb;
        public final float makeupDb;

        Snapshot(float leftGain, float rightGain, boolean mono, String routeType, float balanceDb, float makeupDb) {
            this.leftGain = leftGain;
            this.rightGain = rightGain;
            this.mono = mono;
            this.isNeutral = !mono
                    && Math.abs(leftGain - 1.0f) < 1e-4f
                    && Math.abs(rightGain - 1.0f) < 1e-4f;
            this.routeType = routeType;
            this.balanceDb = balanceDb;
            this.makeupDb = makeupDb;
        }
    }

    private static final Snapshot NEUTRAL_SPEAKER_SNAPSHOT =
            new Snapshot(1.0f, 1.0f, false, "speaker", 0.0f, 0.0f);

    private static volatile float targetBalanceDb = 0.0f;
    private static volatile float targetMakeupDb = 0.0f;
    private static volatile boolean monoEnabled = false;
    private static volatile String activeRouteType = "speaker";
    private static volatile Snapshot currentSnapshot = NEUTRAL_SPEAKER_SNAPSHOT;
    private static volatile boolean initialized = false;

    private EarBalanceState() {}

    private static Snapshot buildSnapshot(float balanceDb, float makeupDb, boolean mono, String routeType) {
        String safeRoute = (routeType == null || routeType.isEmpty()) ? "speaker" : routeType;
        boolean isHeadphones = "headphones".equals(safeRoute);
        if (!isHeadphones) {
            return NEUTRAL_SPEAKER_SNAPSHOT;
        }
        float[] gains = computeChannelGains(balanceDb, makeupDb);
        return new Snapshot(gains[0], gains[1], mono, safeRoute, balanceDb, makeupDb);
    }

    public static Snapshot getSnapshot() {
        return currentSnapshot;
    }

    /**
     * Initializes state from SharedPreferences on cold start (notification / BT button / Android Auto),
     * gating restored headphone balance against the current Android AudioManager output route.
     */
    public static synchronized void init(Context context) {
        if (initialized || context == null) return;
        initialized = true;
        try {
            SharedPreferences prefs = context.getApplicationContext()
                    .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE);
            float savedBalance = clampBalanceDb(prefs.getFloat(KEY_BALANCE_DB, 0.0f));
            float savedMakeup = clampMakeupDb(prefs.getFloat(KEY_MAKEUP_DB, 0.0f));
            boolean savedMono = prefs.getBoolean(KEY_MONO, false);
            String savedRoute = prefs.getString(KEY_ROUTE_TYPE, "speaker");

            if ("headphones".equals(savedRoute) && isHeadphoneOutputConnected(context)) {
                targetBalanceDb = savedBalance;
                targetMakeupDb = savedMakeup;
                monoEnabled = savedMono;
                activeRouteType = savedRoute;
                currentSnapshot = buildSnapshot(savedBalance, savedMakeup, savedMono, savedRoute);
            } else {
                targetBalanceDb = 0.0f;
                targetMakeupDb = 0.0f;
                monoEnabled = false;
                activeRouteType = "speaker";
                currentSnapshot = NEUTRAL_SPEAKER_SNAPSHOT;
            }
        } catch (Throwable ignored) {
            targetBalanceDb = 0.0f;
            targetMakeupDb = 0.0f;
            monoEnabled = false;
            activeRouteType = "speaker";
            currentSnapshot = NEUTRAL_SPEAKER_SNAPSHOT;
        }
    }

    /**
     * Updates in-memory state synchronously first so both active and standby processors
     * see the new values immediately, then persists asynchronously to SharedPreferences.
     */
    public static void setState(
            Context context,
            float balanceDb,
            float makeupDb,
            boolean mono,
            String routeType) {
        float clampedBal = clampBalanceDb(balanceDb);
        float clampedMakeup = clampMakeupDb(makeupDb);
        String safeRoute = (routeType == null || routeType.isEmpty()) ? "speaker" : routeType;

        targetBalanceDb = clampedBal;
        targetMakeupDb = clampedMakeup;
        monoEnabled = mono;
        activeRouteType = safeRoute;
        currentSnapshot = buildSnapshot(clampedBal, clampedMakeup, mono, safeRoute);
        initialized = true;

        if (context != null) {
            try {
                context.getApplicationContext()
                        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                        .edit()
                        .putFloat(KEY_BALANCE_DB, clampedBal)
                        .putFloat(KEY_MAKEUP_DB, clampedMakeup)
                        .putBoolean(KEY_MONO, mono)
                        .putString(KEY_ROUTE_TYPE, safeRoute)
                        .apply();
            } catch (Throwable ignored) {}
        }
    }

    /** Pure in-memory setter for JVM unit tests (no Android Context required). */
    public static void setStateForTest(float balanceDb, float makeupDb, boolean mono) {
        setStateForTest(balanceDb, makeupDb, mono, "headphones");
    }

    /** Pure in-memory setter with explicit route type for JVM unit tests. */
    public static void setStateForTest(float balanceDb, float makeupDb, boolean mono, String routeType) {
        float clampedBal = clampBalanceDb(balanceDb);
        float clampedMakeup = clampMakeupDb(makeupDb);
        String safeRoute = (routeType == null || routeType.isEmpty()) ? "speaker" : routeType;
        targetBalanceDb = clampedBal;
        targetMakeupDb = clampedMakeup;
        monoEnabled = mono;
        activeRouteType = safeRoute;
        currentSnapshot = buildSnapshot(clampedBal, clampedMakeup, mono, safeRoute);
        initialized = true;
    }

    public static void resetForTest() {
        targetBalanceDb = 0.0f;
        targetMakeupDb = 0.0f;
        monoEnabled = false;
        activeRouteType = "speaker";
        currentSnapshot = NEUTRAL_SPEAKER_SNAPSHOT;
        initialized = false;
    }

    public static float getTargetBalanceDb() {
        return targetBalanceDb;
    }

    public static float getTargetMakeupDb() {
        return targetMakeupDb;
    }

    public static boolean isMonoEnabled() {
        return monoEnabled;
    }

    public static String getActiveRouteType() {
        return activeRouteType;
    }

    public static float clampBalanceDb(float db) {
        if (Float.isNaN(db)) return 0.0f;
        return Math.max(MIN_BALANCE_DB, Math.min(MAX_BALANCE_DB, db));
    }

    public static float clampMakeupDb(float db) {
        if (Float.isNaN(db)) return 0.0f;
        return Math.max(0.0f, Math.min(MAX_MAKEUP_DB, db));
    }

    /**
     * Computes linear [leftGain, rightGain] for a given balanceDb and symmetric makeupDb.
     */
    public static float[] computeChannelGains(float balanceDb, float makeupDb) {
        float bal = clampBalanceDb(balanceDb);
        float mk = clampMakeupDb(makeupDb);
        float leftDb = (bal > 0.0f ? -bal : 0.0f) + mk;
        float rightDb = (bal < 0.0f ? bal : 0.0f) + mk;
        float leftGain = (float) Math.pow(10.0, leftDb / 20.0);
        float rightGain = (float) Math.pow(10.0, rightDb / 20.0);
        return new float[] {leftGain, rightGain};
    }

    private static boolean isHeadphoneOutputConnected(Context context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false;
        try {
            AudioManager am = (AudioManager) context.getSystemService(Context.AUDIO_SERVICE);
            if (am == null) return false;
            AudioDeviceInfo[] outputs = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS);
            for (AudioDeviceInfo dev : outputs) {
                int type = dev.getType();
                if (type == AudioDeviceInfo.TYPE_WIRED_HEADSET
                        || type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES
                        || type == AudioDeviceInfo.TYPE_USB_HEADSET
                        || type == AudioDeviceInfo.TYPE_HEARING_AID
                        || type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP
                        || (Build.VERSION.SDK_INT >= 31 && type == AudioDeviceInfo.TYPE_BLE_HEADSET)) {
                    return true;
                }
            }
        } catch (Throwable ignored) {}
        return false;
    }
}
