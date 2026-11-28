/*
 * VidSaver
 * Copyright © 2026 KKsarkar. All rights reserved.
 */

package com.vidsaver.app

import android.app.Application
import android.content.Context
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.io.File

data class UiState(
    val ready: Boolean = false,
    val busy: Boolean = false,
    val canCancel: Boolean = false,
    /** -1 = unknown (indeterminate bar), 0..100 = percent */
    val progress: Int = -1,
    val status: String = "",
    val log: String = "",
    /** true after a failed download, so the UI can offer a "Details" button with the log */
    val failed: Boolean = false,
    /** "instagram" when Instagram refused the video and a login would help. */
    val loginSite: String? = null,
    /** Small preview of the video being downloaded: image file (thumbnail or a frame) and its title. */
    val thumbPath: String? = null,
    val previewTitle: String? = null,
    /** content:// link of the saved file, so the preview can open it; plus its type. */
    val savedUri: String? = null,
    val savedMime: String? = null,
)

class DownloadViewModel(app: Application) : AndroidViewModel(app) {

    companion object {
        const val STORY_MSG = "Facebook Stories are only visible to logged-in friends, so they can't be downloaded."
    }

    private val _state = MutableStateFlow(UiState(busy = true, status = "Starting up… (first launch takes a moment)"))
    val state: StateFlow<UiState> = _state

    private val processId = "vidsaver-download"
    private var job: Job? = null
    @Volatile private var cancelled = false

    private val ctx: Context get() = getApplication()
    private val thumbsDir: File get() = File(ctx.cacheDir, "thumbs")
    private val prefs get() = ctx.getSharedPreferences("vidsaver", Context.MODE_PRIVATE)

    init {
        viewModelScope.launch(Dispatchers.IO) {
            try {
                YoutubeDL.getInstance().init(ctx)
                FFmpeg.getInstance().init(ctx)
                try { installPlugins() } catch (_: Exception) { /* only Threads would be affected */ }
            } catch (e: Exception) {
                _state.update { it.copy(busy = false, status = "Setup failed: ${e.message}") }
                return@launch
            }
            // Sites change often; a fresh yt-dlp keeps downloads working. Auto-update at most once a day.
            val last = prefs.getLong("last_update", 0L)
            if (System.currentTimeMillis() - last > 24L * 60 * 60 * 1000) {
                runUpdate(silent = true)
            }
            _state.update { it.copy(ready = true, busy = false, status = "Ready. Paste or share a video link.") }
        }
    }

    /**
     * @param maxHeight video resolution limit (e.g. 720). 0 = Auto (whatever resolution the link has, best first).
     * @param audioKbps MP3 bitrate (320, 256, 192, 128). 0 = Auto.
     *
     * Tries several methods one after another (site-specific fallbacks + a basic retry) until one works.
     */
    fun download(url: String, audioOnly: Boolean, maxHeight: Int, audioKbps: Int) {
        if (job?.isActive == true || !_state.value.ready) return
        cancelled = false
        job = viewModelScope.launch(Dispatchers.IO) {
            val tmp = File(ctx.cacheDir, "dl").apply { deleteRecursively(); mkdirs() }
            thumbsDir.apply { deleteRecursively(); mkdirs() }
            _state.update {
                it.copy(busy = true, canCancel = true, progress = -1, status = "Getting video info…", log = "", failed = false,
                    loginSite = null, thumbPath = null, previewTitle = null, savedUri = null, savedMime = null)
            }
            val log: (String) -> Unit = { line -> _state.update { it.copy(log = appendLog(it.log, line)) } }
            var target = url

            // Each attempt is one way of getting the video; the first one that produces a file wins.
            val attempts = mutableListOf<Pair<String, suspend () -> Unit>>()
            var cookiesFile: File? = null
            val ytdlp: (Boolean, String?) -> Unit = { simple, extractorArgs ->
                runYtDlp(buildRequest(target, tmp, audioOnly, maxHeight, audioKbps, simple).apply {
                    extractorArgs?.let { addOption("--extractor-args", it) }
                    cookiesFile?.let { addOption("--cookies", it.absolutePath) }
                })
            }
            val direct: (ResolvedMedia?) -> Unit = { media ->
                if (media == null || media.videos.isEmpty()) throw IllegalStateException("No video found by the fallback method")
                downloadDirect(media, tmp, audioOnly, maxHeight, audioKbps)
            }
            when {
                MediaResolver.isInstagram(url) -> {
                    val code = MediaResolver.instagramShortcode(url)
                    log("[VidSaver] Instagram login in app: ${if (IgLogin.isLoggedIn()) "yes" else "no"}")
                    attempts += "Instagram (direct)" to { direct(MediaResolver.resolveInstagram(url, log, IgLogin.cookieHeader())) }
                    if (code != null) attempts += "Instagram (browser)" to {
                        val videos = WebViewExtractor.instagram(ctx, code, log)
                        direct(if (videos.isEmpty()) null else ResolvedMedia("Instagram", code, videos, "https://www.instagram.com/p/$code/"))
                    }
                    attempts += "yt-dlp" to {
                        cookiesFile = IgLogin.cookiesFile(ctx)
                        ytdlp(false, null)
                    }
                }
                MediaResolver.isTwitter(url) -> {
                    attempts += "yt-dlp" to { ytdlp(false, null) }
                    attempts += "yt-dlp (syndication API)" to { ytdlp(false, "twitter:api=syndication") }
                    attempts += "fxtwitter / vxtwitter" to { direct(MediaResolver.resolveTwitter(url, log)) }
                }
                MediaResolver.isFacebook(url) -> {
                    attempts += "yt-dlp" to {
                        target = MediaResolver.resolveFacebookLink(url, log)
                        if (MediaResolver.isFacebookStory(target)) throw IllegalStateException(STORY_MSG)
                        ytdlp(false, null)
                    }
                    attempts += "basic settings" to { ytdlp(true, null) }
                }
                else -> {
                    attempts += "yt-dlp" to { ytdlp(false, null) }
                    attempts += "basic settings" to { ytdlp(true, null) }
                }
            }

            try {
                var lastError: Exception? = null
                for ((i, attempt) in attempts.withIndex()) {
                    if (cancelled) break
                    tmp.listFiles()?.forEach { it.deleteRecursively() }
                    if (i > 0) {
                        _state.update { it.copy(progress = -1, status = "Trying another way (${i + 1}/${attempts.size})…") }
                    }
                    log("---- method ${i + 1}: ${attempt.first} ----")
                    try {
                        attempt.second()
                        val files = tmp.listFiles()
                            ?.filter { it.isFile && it.length() > 0 && !it.name.endsWith(".part") && !it.name.endsWith(".ytdl") }
                            .orEmpty()
                        if (files.isEmpty()) throw IllegalStateException("No file was produced")

                        _state.update { it.copy(canCancel = false, progress = -1, status = "Saving…") }
                        // No thumbnail from the site? Take a frame from the downloaded video for the preview.
                        if (_state.value.thumbPath == null) {
                            files.firstNotNullOfOrNull { Preview.frameFrom(it, File(thumbsDir, "frame.jpg")) }
                                ?.let { f -> _state.update { it.copy(thumbPath = f.absolutePath) } }
                        }
                        if (_state.value.previewTitle == null) {
                            _state.update { it.copy(previewTitle = Preview.titleFromFileName(files.first().name)) }
                        }
                        val saved = files.map { Storage.saveToDownloads(ctx, it) }
                        _state.update {
                            it.copy(busy = false, canCancel = false, progress = 100,
                                status = "✓ Saved to " + saved.joinToString("\n") { s -> s.path },
                                savedUri = saved.first().uri?.toString(), savedMime = saved.first().mime)
                        }
                        return@launch
                    } catch (e: Exception) {
                        if (cancelled || e is kotlinx.coroutines.CancellationException) throw e
                        lastError = e
                        log("ERROR: " + (e.message ?: e.toString()))
                        if (e.message == STORY_MSG) break
                    }
                }
                throw lastError ?: IllegalStateException("Download failed")
            } catch (e: Exception) {
                val msg = if (cancelled) "Cancelled." else friendlyError(e, url)
                val needLogin = !cancelled && MediaResolver.isInstagram(url) && !IgLogin.isLoggedIn()
                _state.update {
                    it.copy(busy = false, canCancel = false, progress = 0, status = msg, failed = !cancelled,
                        loginSite = if (needLogin) "instagram" else null)
                }
            } finally {
                tmp.deleteRecursively()
            }
        }
    }

    /** Downloads direct video links found by MediaResolver (one file per video in the post). */
    private fun downloadDirect(media: ResolvedMedia, tmp: File, audioOnly: Boolean, maxHeight: Int, audioKbps: Int) {
        media.videos.forEachIndexed { i, versions ->
            val v = MediaResolver.pick(versions, maxHeight) ?: return@forEachIndexed
            val suffix = if (media.videos.size > 1) "_${i + 1}" else ""
            if (i == 0) _state.update { it.copy(previewTitle = it.previewTitle ?: "${media.site} video") }
            val req = YoutubeDLRequest(v.url).apply {
                addOption("--no-mtime")
                addOption("--newline")
                addOption("-o", tmp.absolutePath + "/${media.site}_${media.id}$suffix.%(ext)s")
                addOption("--add-header", "Referer:${media.referer}")
                addOption("--add-header", "User-Agent:Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36")
                if (audioOnly) {
                    addOption("-x")
                    addOption("--audio-format", "mp3")
                    addOption("--audio-quality", if (audioKbps > 0) "${audioKbps}K" else "0")
                }
            }
            runYtDlp(req)
        }
    }

    private fun buildRequest(
        url: String, tmp: File, audioOnly: Boolean, maxHeight: Int, audioKbps: Int, simple: Boolean,
    ) = YoutubeDLRequest(url).apply {
        addOption("--no-playlist")
        addOption("--no-mtime")
        addOption("--newline")
        addOption("-o", tmp.absolutePath + "/%(title).80B [%(id)s].%(ext)s")
        // Small preview: the site's thumbnail goes to a separate folder (not saved to Downloads).
        addOption("--write-thumbnail")
        addOption("-o", "thumbnail:" + thumbsDir.absolutePath + "/thumb.%(ext)s")
        when {
            audioOnly -> {
                addOption("-f", if (simple) "b" else "ba/b")
                addOption("-x")
                addOption("--audio-format", "mp3")
                addOption("--audio-quality", if (audioKbps > 0) "${audioKbps}K" else "0")
            }
            simple -> {
                // Basic fallback: let yt-dlp pick whatever works.
                addOption("-f", "bv*+ba/b")
            }
            maxHeight > 0 -> {
                // Highest resolution not above the chosen one (short side, so vertical videos work too),
                // preferring MP4/M4A so the file plays everywhere.
                addOption("-f", "bv*+ba/b")
                addOption("-S", "res:$maxHeight,ext:mp4:m4a")
                addOption("--merge-output-format", "mp4")
            }
            else -> {
                // Auto: exactly the settings of v1.0 (best MP4, falls back to anything).
                addOption("-f", "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b")
                addOption("--merge-output-format", "mp4")
            }
        }
        if (!simple) {
            addYoutubeJsOptions(this)
            if (isThreads(url)) addPluginOptions(this)
        }
    }

    private fun runYtDlp(request: YoutubeDLRequest) {
        YoutubeDL.getInstance().execute(request, processId) { progress, eta, line ->
            // Preview: show the thumbnail as soon as yt-dlp writes it, and the title from the file name.
            // (checked once real download progress starts, so the thumbnail file is complete)
            if (_state.value.thumbPath == null && progress >= 0f) {
                thumbsDir.listFiles()?.firstOrNull { it.isFile && it.length() > 0 && !it.name.endsWith(".part") }
                    ?.let { f -> _state.update { it.copy(thumbPath = f.absolutePath) } }
            }
            if (line.startsWith("[download] Destination:") || line.contains("[Merger] Merging formats into")) {
                val name = line.substringAfterLast('/').trim().trim('"')
                if (name.isNotEmpty()) _state.update { it.copy(previewTitle = Preview.titleFromFileName(name)) }
            }
            _state.update { s ->
                val pct = progress.toInt()
                val status = when {
                    line.contains("[Merger]") || line.contains("[ExtractAudio]") -> "Processing file…"
                    pct in 0..100 -> "Downloading $pct%" + if (eta > 0) " • ${eta}s left" else ""
                    else -> s.status
                }
                s.copy(progress = if (pct in 0..100) pct else s.progress, status = status, log = appendLog(s.log, line))
            }
        }
    }

    private fun isThreads(url: String): Boolean {
        val host = try { java.net.URI(url).host.orEmpty().lowercase() } catch (_: Exception) { "" }
        return host == "threads.net" || host.endsWith(".threads.net") ||
            host == "threads.com" || host.endsWith(".threads.com")
    }


    fun cancel() {
        cancelled = true
        try { YoutubeDL.getInstance().destroyProcessById(processId) } catch (_: Exception) {}
        job?.cancel()
        _state.update { it.copy(busy = false, canCancel = false, progress = 0, status = "Cancelled.") }
    }

    fun updateYtDlp() {
        if (_state.value.busy) return
        viewModelScope.launch(Dispatchers.IO) { runUpdate(silent = false) }
    }

    private fun runUpdate(silent: Boolean) {
        _state.update { it.copy(busy = true, progress = -1, status = "Updating yt-dlp…") }
        try {
            val result = YoutubeDL.getInstance().updateYoutubeDL(ctx)
            prefs.edit().putLong("last_update", System.currentTimeMillis()).apply()
            val version = YoutubeDL.getInstance().version(ctx) ?: "?"
            if (!silent) {
                _state.update { it.copy(busy = false, progress = 0, status = "yt-dlp $version ($result)") }
            }
        } catch (e: Exception) {
            if (!silent) {
                _state.update { it.copy(busy = false, progress = 0, status = "Update failed: ${e.message}") }
            }
        }
        if (silent) _state.update { it.copy(busy = false) }
    }

    /**
     * youtubedl-android already passes its bundled QuickJS (--js-runtimes) on every run.
     * Newer yt-dlp also needs the "EJS" solver scripts for YouTube; allow fetching them if missing.
     */
    private fun addYoutubeJsOptions(request: YoutubeDLRequest) {
        val version = try { YoutubeDL.getInstance().version(ctx) } catch (_: Exception) { null } ?: return
        if (version < "2025.11.12") return // older yt-dlp doesn't know this option
        request.addOption("--remote-components", "ejs:github")
    }

    /**
     * yt-dlp has no built-in Threads extractor. We ship the public-domain
     * "yt-dlp-threads" plugin in assets and copy it to app storage, laid out the way
     * `--plugin-dirs` expects: DIR / PACKAGE / yt_dlp_plugins / extractor / threads.py
     */
    private val pluginRoot: File get() = File(ctx.filesDir, "ytdlp-plugins")

    private fun installPlugins() {
        val rel = "vidsaver/yt_dlp_plugins/extractor"
        val outDir = File(pluginRoot, rel).apply { mkdirs() }
        val names = ctx.assets.list("ytdlp-plugins/$rel").orEmpty()
        for (name in names) {
            ctx.assets.open("ytdlp-plugins/$rel/$name").use { input ->
                File(outDir, name).outputStream().use { input.copyTo(it) }
            }
        }
    }

    private fun addPluginOptions(request: YoutubeDLRequest) {
        val version = try { YoutubeDL.getInstance().version(ctx) } catch (_: Exception) { null } ?: return
        if (version < "2024.10.22") return // --plugin-dirs was added in this release
        if (pluginRoot.isDirectory) request.addOption("--plugin-dirs", pluginRoot.absolutePath)
    }

    private fun friendlyError(e: Exception, url: String): String {
        val raw = e.message ?: e.toString()
        val m = raw.lowercase()
        val hint = when {
            raw == STORY_MSG -> STORY_MSG
            "unable to resolve host" in m || "network" in m || "timed out" in m || "no address associated" in m ->
                "Network problem. Check your internet and try again."
            MediaResolver.isInstagram(url) && !IgLogin.isLoggedIn() ->
                "Instagram shows this reel only to logged-in users, so no app can get it without a login. Tap \"Instagram login\" below once (any Instagram account) — then reels like this download too."
            MediaResolver.isInstagram(url) ->
                "Instagram didn't give this video even with login (private account you don't follow, or deleted). Try again later."
            MediaResolver.isTwitter(url) && "no video" in m ->
                "No video found in this post. It may be a photo/text post, or only visible after login."
            "login" in m || "cookies" in m || "private" in m || "rate-limit" in m ->
                "This video is private or the site blocked it. Try again later or another link."
            "unsupported url" in m -> "This link isn't supported. Tap \"Update yt-dlp\" and try again."
            else -> "Download failed. Tap \"Update yt-dlp\" and try again."
        }
        if (hint == STORY_MSG) return hint
        // Show the real error line too, so it can be reported.
        val errLine = raw.lineSequence().map { it.trim() }.lastOrNull { it.startsWith("ERROR") }
            ?: raw.lineSequence().map { it.trim() }.lastOrNull { it.isNotEmpty() } ?: ""
        return if (errLine.isEmpty()) hint else "$hint\n\n${errLine.take(300)}"
    }

    private fun appendLog(log: String, line: String): String {
        if (line.isBlank()) return log
        val next = if (log.isEmpty()) line else "$log\n$line"
        return if (next.length > 6000) next.takeLast(6000) else next
    }
}
