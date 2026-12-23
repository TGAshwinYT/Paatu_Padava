package com.tamilgaming.paatupadava

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Headless Android WebView bridge that loads a lightweight YouTube embed page
 * so YouTube's own BotGuard JS mints a valid `poToken` + `visitorData`.
 */
class YouTubePoTokenBridge(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "generatePoToken" -> {
                val videoId = call.argument<String>("videoId")?.takeIf { it.length == 11 } ?: "dQw4w9WgXcQ"
                generatePoToken(videoId, result)
            }
            else -> result.notImplemented()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun generatePoToken(videoId: String, result: MethodChannel.Result) {
        mainHandler.post {
            val completed = AtomicBoolean(false)
            var webView: WebView? = null

            fun finish(payload: Map<String, String>?) {
                if (!completed.compareAndSet(false, true)) return
                mainHandler.post {
                    try {
                        webView?.stopLoading()
                        webView?.destroy()
                    } catch (_: Exception) {}
                    webView = null
                    result.success(payload)
                }
            }

            // Hard 11s safety timeout so caller never hangs.
            mainHandler.postDelayed({ finish(null) }, 11_000L)

            try {
                val wv = WebView(context.applicationContext)
                webView = wv
                wv.settings.apply {
                    javaScriptEnabled = true
                    domStorageEnabled = true
                    mediaPlaybackRequiresUserGesture = true
                    cacheMode = WebSettings.LOAD_DEFAULT
                    mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                }

                val jsBridge = object {
                    @JavascriptInterface
                    fun onPlayerRequest(bodyJson: String?, visitorFallback: String?) {
                        try {
                            var poToken = ""
                            var visitorData = visitorFallback ?: ""
                            if (!bodyJson.isNullOrBlank()) {
                                val json = JSONObject(bodyJson)
                                val sid = json.optJSONObject("serviceIntegrityDimensions")
                                val pot = sid?.optString("poToken", "") ?: ""
                                if (pot.isNotEmpty()) poToken = pot
                                val client = json.optJSONObject("context")?.optJSONObject("client")
                                val vd = client?.optString("visitorData", "") ?: ""
                                if (vd.isNotEmpty()) visitorData = vd
                            }
                            if (poToken.isNotEmpty()) {
                                finish(mapOf("poToken" to poToken, "visitorData" to visitorData))
                            }
                        } catch (_: Exception) {}
                    }
                }

                wv.addJavascriptInterface(jsBridge, "PaatuPoToken")

                val hookScript = """
                    (function() {
                      if (window.__paatuPotHooked) return;
                      window.__paatuPotHooked = true;
                      function getVisitor() {
                        try { return (window.ytcfg && window.ytcfg.get && window.ytcfg.get('VISITOR_DATA')) || ''; } catch (e) { return ''; }
                      }
                      function inspectBody(body) {
                        if (typeof body === 'string' && body.indexOf('poToken') !== -1) {
                          try { window.PaatuPoToken.onPlayerRequest(body, getVisitor()); } catch (e) {}
                        }
                      }
                      var origFetch = window.fetch;
                      if (origFetch) {
                        window.fetch = function(input, init) {
                          try { if (init && init.body) inspectBody(init.body); } catch (e) {}
                          return origFetch.apply(this, arguments);
                        };
                      }
                      var origSend = XMLHttpRequest.prototype.send;
                      XMLHttpRequest.prototype.send = function(body) {
                        try { inspectBody(body); } catch (e) {}
                        return origSend.apply(this, arguments);
                      };
                      // Mute any video element so offscreen trigger is silent.
                      setInterval(function() {
                        try {
                          var vids = document.querySelectorAll('video,audio');
                          for (var i = 0; i < vids.length; i++) { vids[i].muted = true; vids[i].volume = 0; }
                        } catch (e) {}
                      }, 250);
                    })();
                """.trimIndent()

                wv.webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean = false

                    override fun onPageStarted(view: WebView?, url: String?, favicon: android.graphics.Bitmap?) {
                        super.onPageStarted(view, url, favicon)
                        view?.evaluateJavascript(hookScript, null)
                    }

                    override fun onPageFinished(view: WebView?, url: String?) {
                        super.onPageFinished(view, url)
                        view?.evaluateJavascript(hookScript, null)
                        // Trigger embed player initialization silently after short delay to mint poToken.
                        mainHandler.postDelayed({
                            if (completed.get()) return@postDelayed
                            view?.evaluateJavascript(
                                """
                                (function() {
                                  var btn = document.querySelector('.ytp-large-play-button');
                                  if (btn) btn.click();
                                })();
                                """.trimIndent(),
                                null
                            )
                        }, 800L)
                    }
                }

                wv.loadUrl("https://www.youtube.com/embed/$videoId?autoplay=0&controls=0")
            } catch (_: Exception) {
                finish(null)
            }
        }
    }
}
