/*
 * VidSaver
 * Copyright © 2026 KKsarkar. All rights reserved.
 */

package com.vidsaver.app

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import java.io.File

/** Helpers for the small preview of the video being downloaded. */
object Preview {

    private val videoExt = setOf("mp4", "m4v", "mov", "mkv", "webm", "3gp")

    /** Saves a frame (~1 s in) of a video file as a small JPEG. null for audio files or on failure. */
    fun frameFrom(video: File, out: File): File? {
        if (video.extension.lowercase() !in videoExt) return null
        val r = MediaMetadataRetriever()
        return try {
            r.setDataSource(video.absolutePath)
            val frame = r.getFrameAtTime(1_000_000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: r.getFrameAtTime(0) ?: return null
            val w = 480
            val h = (frame.height * w / frame.width.coerceAtLeast(1)).coerceAtLeast(1)
            val small = Bitmap.createScaledBitmap(frame, w, h, true)
            out.parentFile?.mkdirs()
            out.outputStream().use { small.compress(Bitmap.CompressFormat.JPEG, 85, it) }
            out
        } catch (_: Exception) {
            null
        } finally {
            try { r.release() } catch (_: Exception) {}
        }
    }

    /** "My video [abc123].mp4" -> "My video". */
    fun titleFromFileName(name: String): String =
        name.substringBeforeLast('.').replace(Regex("""\s*\[[^\]]+]$"""), "").ifBlank { name }
}
