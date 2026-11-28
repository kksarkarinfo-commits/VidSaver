/*
 * VidSaver
 * Copyright © 2026 KKsarkar. All rights reserved.
 */

package com.vidsaver.app

import android.annotation.SuppressLint
import android.content.Context
import android.os.Bundle
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.LinearLayout
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import com.google.android.material.button.MaterialButton
import java.io.File

/** Instagram login kept in the app's WebView cookies. Only asked for when Instagram refuses a video. */
object IgLogin {
    private const val URL = "https://www.instagram.com"

    fun cookieHeader(): String? = try { CookieManager.getInstance().getCookie(URL) } catch (_: Exception) { null }

    fun isLoggedIn(): Boolean = cookieHeader()?.contains("sessionid=") == true

    /** Netscape cookies.txt for yt-dlp, or null when not logged in. */
    fun cookiesFile(ctx: Context): File? {
        val header = cookieHeader() ?: return null
        if (!header.contains("sessionid=")) return null
        val expiry = System.currentTimeMillis() / 1000 + 30L * 24 * 60 * 60
        val lines = header.split(';').mapNotNull { part ->
            val k = part.substringBefore('=').trim()
            val v = part.substringAfter('=', "").trim()
            if (k.isEmpty() || v.isEmpty()) null else ".instagram.com\tTRUE\t/\tTRUE\t$expiry\t$k\t$v"
        }
        return File(ctx.cacheDir, "ig_cookies.txt").apply {
            writeText("# Netscape HTTP Cookie File\n" + lines.joinToString("\n") + "\n")
        }
    }
}

/** Shows Instagram's login page. Closes by itself once the login cookie appears. */
class LoginActivity : AppCompatActivity() {

    private lateinit var web: WebView

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val pad = (8 * resources.displayMetrics.density).toInt()
        val done = MaterialButton(this).apply {
            text = getString(R.string.login_done)
            setOnClickListener { close() }
        }
        web = WebView(this).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.userAgentString = settings.userAgentString.replace("; wv", "")
            webChromeClient = WebChromeClient()
            webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView, url: String?) {
                    if (IgLogin.isLoggedIn()) close()
                }
            }
        }
        CookieManager.getInstance().setAcceptCookie(true)
        CookieManager.getInstance().setAcceptThirdPartyCookies(web, true)
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
            setPadding(pad, pad, pad, 0)
            addView(done, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(web)
        })
        if (savedInstanceState == null) web.loadUrl("https://www.instagram.com/accounts/login/")
    }

    private var closed = false

    private fun close() {
        if (closed) return
        closed = true
        CookieManager.getInstance().flush()
        Toast.makeText(
            this,
            if (IgLogin.isLoggedIn()) R.string.login_ok else R.string.login_not_yet,
            Toast.LENGTH_LONG,
        ).show()
        finish()
    }

    override fun onDestroy() {
        if (::web.isInitialized) web.destroy()
        super.onDestroy()
    }
}
