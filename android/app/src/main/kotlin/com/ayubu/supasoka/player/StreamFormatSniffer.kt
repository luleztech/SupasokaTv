package com.ayubu.supasoka.player

import java.net.HttpURLConnection
import java.net.URL

/**
 * Reads the first bytes of an extension-less link and picks HLS, DASH, or a
 * plain file. A web page returns null so the caller can keep looking.
 */
object StreamFormatSniffer {
    fun sniff(url: String, headers: Map<String, String>): OrizonPlayerFactory.Format? {
        val trimmed = url.trim()
        if (!trimmed.startsWith("http", ignoreCase = true)) return null
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(trimmed).openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = true
                connectTimeout = 3_000
                readTimeout = 3_000
                requestMethod = "GET"
                setRequestProperty("Range", "bytes=0-2047")
                PlaybackHttpHeaders.merge(headers, trimmed).forEach { (name, value) ->
                    setRequestProperty(name, value)
                }
            }
            val code = connection.responseCode
            if (code !in 200..299 && code != 206) return null
            val type = connection.contentType?.lowercase().orEmpty()
            val body = connection.inputStream.use { input ->
                val buf = ByteArray(2048)
                val n = input.read(buf)
                if (n <= 0) "" else String(buf, 0, n, Charsets.UTF_8).trimStart()
            }
            when {
                body.startsWith("#EXTM3U") ||
                    type.contains("mpegurl") ||
                    type.contains("vnd.apple.mpegurl") -> OrizonPlayerFactory.Format.HLS
                body.contains("<MPD") || type.contains("dash+xml") ->
                    OrizonPlayerFactory.Format.DASH
                type.startsWith("video/") ||
                    type.startsWith("audio/") ||
                    type.contains("mp2t") ||
                    type.contains("mp4") -> OrizonPlayerFactory.Format.PROGRESSIVE
                else -> null
            }
        } catch (_: Exception) {
            null
        } finally {
            connection?.disconnect()
        }
    }
}
