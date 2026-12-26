package com.tamilgaming.paatupadava

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.view.KeyEvent
import android.widget.RemoteViews
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class MusicWidgetProvider : AppWidgetProvider() {

    companion object {
        const val ACTION_PLAY_PAUSE = "com.tamilgaming.paatupadava.WIDGET_PLAY_PAUSE"
        const val ACTION_PREV = "com.tamilgaming.paatupadava.WIDGET_PREV"
        const val ACTION_NEXT = "com.tamilgaming.paatupadava.WIDGET_NEXT"
        private const val PREFS_NAME = "paatu_widget_prefs"
        private const val ART_CACHE_FILE = "widget_art.jpg"
        private const val MAX_WIDGET_ART_PX = 256

        private val decodeExecutor = Executors.newSingleThreadExecutor()
        private val updateGen = AtomicInteger(0)

        @Volatile private var lastTitle: String = "Paatu Padava"
        @Volatile private var lastArtist: String = "Tap to play"
        @Volatile private var lastIsPlaying: Boolean = false
        @Volatile private var lastCoverBytes: ByteArray? = null
        @Volatile private var lastCoverUrl: String? = null

        private fun fetchRemoteCoverBytes(urlStr: String): ByteArray? {
            return try {
                val conn = (java.net.URL(urlStr).openConnection() as java.net.HttpURLConnection).apply {
                    connectTimeout = 4000
                    readTimeout = 4000
                    instanceFollowRedirects = true
                }
                try {
                    if (conn.responseCode !in 200..299) return null
                    conn.inputStream.use { input ->
                        val out = java.io.ByteArrayOutputStream()
                        val buf = ByteArray(8192)
                        var total = 0
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            total += n
                            if (total > 524288) return null
                            out.write(buf, 0, n)
                        }
                        out.toByteArray()
                    }
                } finally {
                    conn.disconnect()
                }
            } catch (_: Throwable) {
                null
            }
        }

        private fun ensurePrefsLoaded(context: Context) {
            try {
                val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                lastTitle = prefs.getString("title", "Paatu Padava") ?: "Paatu Padava"
                lastArtist = prefs.getString("artist", "Tap to play") ?: "Tap to play"
                lastIsPlaying = prefs.getBoolean("is_playing", false)
            } catch (_: Throwable) {}
        }

        private fun decodeBoundedBitmap(bytes: ByteArray?): Bitmap? {
            if (bytes == null || bytes.isEmpty()) return null
            return try {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                var sampleSize = 1
                val maxSide = maxOf(bounds.outWidth, bounds.outHeight)
                while (maxSide / sampleSize > MAX_WIDGET_ART_PX) {
                    sampleSize *= 2
                }
                val opts = BitmapFactory.Options().apply {
                    inSampleSize = sampleSize
                    inPreferredConfig = Bitmap.Config.RGB_565
                }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            } catch (_: Throwable) {
                null
            }
        }

        fun updateAllWidgets(
            context: Context,
            title: String?,
            artist: String?,
            isPlaying: Boolean,
            coverBytes: ByteArray? = null,
            remoteCoverUrl: String? = null
        ) {
            val appCtx = context.applicationContext
            ensurePrefsLoaded(appCtx)
            if (title != null) lastTitle = title
            if (artist != null) lastArtist = artist
            lastIsPlaying = isPlaying
            if (coverBytes != null) lastCoverBytes = coverBytes

            try {
                appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit()
                    .putString("title", lastTitle)
                    .putString("artist", lastArtist)
                    .putBoolean("is_playing", lastIsPlaying)
                    .apply()
            } catch (_: Throwable) {}

            val appWidgetManager = AppWidgetManager.getInstance(appCtx) ?: return
            val componentName = ComponentName(appCtx, MusicWidgetProvider::class.java)
            val widgetIds = appWidgetManager.getAppWidgetIds(componentName)
            if (widgetIds.isEmpty()) return

            val snapTitle = lastTitle
            val snapArtist = lastArtist
            val snapPlaying = lastIsPlaying
            val snapBytes = lastCoverBytes
            val hasNewBytes = coverBytes != null
            val needRemoteFetch = !hasNewBytes &&
                !remoteCoverUrl.isNullOrEmpty() &&
                remoteCoverUrl.startsWith("http") &&
                remoteCoverUrl != lastCoverUrl
            val gen = updateGen.incrementAndGet()

            decodeExecutor.execute {
                if (gen != updateGen.get()) return@execute
                var resolvedBytes = snapBytes
                var updatedCache = hasNewBytes
                if (needRemoteFetch && remoteCoverUrl != null) {
                    val fetched = fetchRemoteCoverBytes(remoteCoverUrl)
                    if (fetched != null && fetched.isNotEmpty()) {
                        resolvedBytes = fetched
                        lastCoverBytes = fetched
                        lastCoverUrl = remoteCoverUrl
                        updatedCache = true
                    }
                }
                val decodedBmp = decodeBoundedBitmap(resolvedBytes)
                    ?: loadCachedArtBitmap(appCtx)
                if (updatedCache && decodedBmp != null) {
                    saveCachedArtBitmap(appCtx, decodedBmp)
                }
                if (gen != updateGen.get()) return@execute
                for (widgetId in widgetIds) {
                    try {
                        val views = buildRemoteViews(appCtx, snapTitle, snapArtist, snapPlaying, decodedBmp)
                        appWidgetManager.updateAppWidget(widgetId, views)
                    } catch (_: Throwable) {}
                }
            }
        }

        private fun saveCachedArtBitmap(context: Context, bmp: Bitmap) {
            try {
                val tmp = File(context.cacheDir, "$ART_CACHE_FILE.tmp")
                val target = File(context.cacheDir, ART_CACHE_FILE)
                FileOutputStream(tmp).use { out ->
                    bmp.compress(Bitmap.CompressFormat.JPEG, 85, out)
                }
                tmp.renameTo(target)
            } catch (_: Throwable) {}
        }

        private fun loadCachedArtBitmap(context: Context): Bitmap? {
            return try {
                val f = File(context.cacheDir, ART_CACHE_FILE)
                if (!f.exists()) null else BitmapFactory.decodeFile(f.absolutePath)
            } catch (_: Throwable) {
                null
            }
        }

        private fun buildRemoteViews(
            context: Context,
            title: String,
            artist: String,
            isPlaying: Boolean,
            coverBitmap: Bitmap?
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.music_widget_layout)

            views.setTextViewText(R.id.widget_song_title, title)
            views.setTextViewText(R.id.widget_artist_name, artist)

            val playPauseIcon = if (isPlaying) {
                android.R.drawable.ic_media_pause
            } else {
                android.R.drawable.ic_media_play
            }
            views.setImageViewResource(R.id.widget_btn_play_pause, playPauseIcon)

            if (coverBitmap != null) {
                views.setImageViewBitmap(R.id.widget_album_art, coverBitmap)
            } else {
                views.setImageViewResource(R.id.widget_album_art, R.drawable.ic_notification)
            }

            // Click root -> Open App
            val openAppIntent = Intent(context, MainActivity::class.java)
            val pendingOpen = PendingIntent.getActivity(
                context,
                0,
                openAppIntent,
                getPendingIntentFlags()
            )
            views.setOnClickPendingIntent(R.id.widget_root, pendingOpen)

            // Button Intents: target AudioService MediaButtonReceiver directly so clicks work even when process is dead
            views.setOnClickPendingIntent(
                R.id.widget_btn_play_pause,
                createMediaButtonPendingIntent(context, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, 101)
            )
            views.setOnClickPendingIntent(
                R.id.widget_btn_prev,
                createMediaButtonPendingIntent(context, KeyEvent.KEYCODE_MEDIA_PREVIOUS, 102)
            )
            views.setOnClickPendingIntent(
                R.id.widget_btn_next,
                createMediaButtonPendingIntent(context, KeyEvent.KEYCODE_MEDIA_NEXT, 103)
            )

            return views
        }

        private fun createMediaButtonPendingIntent(context: Context, keyCode: Int, requestCode: Int): PendingIntent {
            val mediaReceiver = ComponentName(context, "com.ryanheise.audioservice.MediaButtonReceiver")
            val intent = Intent(Intent.ACTION_MEDIA_BUTTON).apply {
                component = mediaReceiver
                putExtra(Intent.EXTRA_KEY_EVENT, KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
            }
            return PendingIntent.getBroadcast(
                context,
                requestCode,
                intent,
                getPendingIntentFlags()
            )
        }

        private fun getPendingIntentFlags(): Int {
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
        }
    }

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        val appCtx = context.applicationContext
        ensurePrefsLoaded(appCtx)
        val snapTitle = lastTitle
        val snapArtist = lastArtist
        val snapPlaying = lastIsPlaying
        val snapBytes = lastCoverBytes
        val gen = updateGen.incrementAndGet()
        decodeExecutor.execute {
            if (gen != updateGen.get()) return@execute
            val decodedBmp = decodeBoundedBitmap(snapBytes) ?: loadCachedArtBitmap(appCtx)
            if (gen != updateGen.get()) return@execute
            for (widgetId in appWidgetIds) {
                try {
                    val views = buildRemoteViews(appCtx, snapTitle, snapArtist, snapPlaying, decodedBmp)
                    appWidgetManager.updateAppWidget(widgetId, views)
                } catch (_: Throwable) {}
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)

        val keyCode = when (intent.action) {
            ACTION_PLAY_PAUSE -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
            ACTION_PREV -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            ACTION_NEXT -> KeyEvent.KEYCODE_MEDIA_NEXT
            else -> null
        }

        if (keyCode != null) {
            try {
                val mediaReceiver = ComponentName(context, "com.ryanheise.audioservice.MediaButtonReceiver")
                val down = Intent(Intent.ACTION_MEDIA_BUTTON).apply {
                    component = mediaReceiver
                    putExtra(Intent.EXTRA_KEY_EVENT, KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
                }
                val up = Intent(Intent.ACTION_MEDIA_BUTTON).apply {
                    component = mediaReceiver
                    putExtra(Intent.EXTRA_KEY_EVENT, KeyEvent(KeyEvent.ACTION_UP, keyCode))
                }
                context.sendBroadcast(down)
                context.sendBroadcast(up)
            } catch (_: Exception) {}
        }
    }
}
