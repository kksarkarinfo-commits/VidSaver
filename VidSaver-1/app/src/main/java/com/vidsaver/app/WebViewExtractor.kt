/*
 * VidSaver
 * Copyright © 2026 KKsarkar. All rights reserved.
 */

package com.vidsaver.app

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import kotlin.coroutines.resume

/**
 * Opens a page in a hidden WebView (a real Chrome engine, so Instagram treats it like a normal browser),
 * then looks for the video in the page HTML, in <video> tags, and in the JSON Instagram's own scripts download.
 * If the user logged in to Instagram inside the app, this WebView is logged in too.
 */
object WebViewExtractor {

    /** Runs before the page's own scripts: copies any fetch/XHR response that mentions a video into window.__vs. */
    private const val HOOK_JS = """
(function(){
  if (window.__vsHooked) return; window.__vsHooked = true; window.__vs = [];
  function keep(t){ try{ if(t && (t.indexOf('video_versions')>=0 || t.indexOf('video_url')>=0) && window.__vs.length<30) window.__vs.push(t.length>800000? t.substring(0,800000): t);}catch(e){} }
  var of = window.fetch;
  if (of) window.fetch = function(){ return of.apply(this, arguments).then(function(r){ try{ r.clone().text().then(keep).catch(function(){}); }catch(e){} return r; }); };
  var oo = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.send = function(){ this.addEventListener('load', function(){ try{ if(!this.responseType || this.responseType==='text') keep(this.responseText); }catch(e){} }); return os.apply(this, arguments); };
})();
"""

    /** Collects what we need from the page and hands it to Kotlin. */
    private const val SCAN_JS = """
(function(){
  try {
    var vids = [];
    document.querySelectorAll('video').forEach(function(v){ var s = v.currentSrc || v.src; if (s && s.indexOf('http')===0) vids.push(s); });
    var html = document.documentElement ? document.documentElement.outerHTML : '';
    if (html.length > 4000000) html = html.substring(0, 4000000);
    VSBridge.report(JSON.stringify({ url: location.href, html: html, videos: vids, net: (window.__vs || []) }));
  } catch (e) { VSBridge.report(JSON.stringify({ url: location.href, html: '', videos: [], net: [], err: '' + e })); }
})();
"""

    private const val MOBILE_UA_SUFFIX_TO_DROP = "; wv"

    suspend fun instagram(ctx: Context, shortcode: String, log: (String) -> Unit): List<List<MediaVersion>> {
        val pages = listOf(
            "https://www.instagram.com/reel/$shortcode/",
            "https://www.instagram.com/p/$shortcode/embed/captioned/",
        )
        for (page in pages) {
            log("[VidSaver] browser: opening $page")
            val found = withContext(Dispatchers.Main) { scanPage(ctx, page, shortcode, log) }
            if (found.isNotEmpty()) return found
        }
        return emptyList()
    }

    /** Parses one scan result. Public so it can be unit-tested. */
    fun parseScan(json: String, shortcode: String, isEmbed: Boolean): List<List<MediaVersion>> {
        val o = try { JSONObject(json) } catch (_: Exception) { return emptyList() }
        // 1) JSON responses captured from Instagram's own scripts
        val net = o.optJSONArray("net") ?: JSONArray()
        for (i in 0 until net.length()) {
            val v = MediaResolver.parseVideoVersionsNear(net.optString(i), shortcode)
            if (v.isNotEmpty()) return v
        }
        val html = o.optString("html")
        // 2) Data embedded in the page HTML
        MediaResolver.parseVideoVersionsNear(html, shortcode).takeIf { it.isNotEmpty() }?.let { return it }
        // 3) Plain <video src="https://..."> (embed pages play the file directly)
        val vids = o.optJSONArray("videos") ?: JSONArray()
        val direct = (0 until vids.length()).map { vids.optString(it) }.filter { it.startsWith("https://") && !it.contains("blob:") }
        if (direct.isNotEmpty()) return direct.distinct().map { listOf(MediaVersion(it, 0, 0)) }
        // 4) og:video, or video_url (only on embed pages, which show just this one post)
        val urls = if (isEmbed) MediaResolver.parseHtmlVideoUrls(html) else MediaResolver.parseOgVideo(html)
        return urls.map { listOf(MediaVersion(it, 0, 0)) }
    }

    @SuppressLint("SetJavaScriptEnabled", "JavascriptInterface", "AddJavascriptInterface")
    private suspend fun scanPage(ctx: Context, url: String, shortcode: String, log: (String) -> Unit): List<List<MediaVersion>> =
        suspendCancellableCoroutine { cont ->
            val handler = Handler(Looper.getMainLooper())
            val web = WebView(ctx.applicationContext)
            var finished = false
            var scans = 0
            val isEmbed = url.contains("/embed")

            fun finish(result: List<List<MediaVersion>>) {
                if (finished) return
                finished = true
                handler.removeCallbacksAndMessages(null)
                try { web.stopLoading(); web.destroy() } catch (_: Exception) {}
                if (cont.isActive) cont.resume(result)
            }

            web.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                mediaPlaybackRequiresUserGesture = false
                userAgentString = userAgentString.replace(MOBILE_UA_SUFFIX_TO_DROP, "")
            }
            CookieManager.getInstance().setAcceptCookie(true)
            CookieManager.getInstance().setAcceptThirdPartyCookies(web, true)

            web.addJavascriptInterface(object {
                @JavascriptInterface
                fun report(json: String) {
                    handler.post {
                        if (finished) return@post
                        val found = parseScan(json, shortcode, isEmbed)
                        if (found.isNotEmpty()) {
                            log("[VidSaver] browser: found ${found.size} video(s)")
                            finish(found)
                        } else if (scans >= 14) {
                            val page = try { JSONObject(json).optString("url") } catch (_: Exception) { "" }
                            log("[VidSaver] browser: no video on page ($page)")
                            finish(emptyList())
                        }
                    }
                }
            }, "VSBridge")

            val docStart = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
            if (docStart) {
                try { WebViewCompat.addDocumentStartJavaScript(web, HOOK_JS, setOf("*")) } catch (_: Exception) {}
            }
            web.webViewClient = object : WebViewClient() {
                override fun onPageStarted(view: WebView, u: String?, favicon: android.graphics.Bitmap?) {
                    if (!docStart) view.evaluateJavascript(HOOK_JS, null)
                }
            }

            // Look every second for up to ~15 s (the page keeps loading data after "finished").
            val tick = object : Runnable {
                override fun run() {
                    if (finished) return
                    scans++
                    web.evaluateJavascript(SCAN_JS, null)
                    handler.postDelayed(this, 1000)
                }
            }
            handler.postDelayed(tick, 2500)
            handler.postDelayed({ log("[VidSaver] browser: timed out"); finish(emptyList()) }, 20_000)
            cont.invokeOnCancellation { handler.post { finish(emptyList()) } }

            web.loadUrl(url)
        }
}
