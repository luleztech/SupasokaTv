package com.ayubu.supasoka.player

import android.net.Uri
import android.util.Log
import com.ayubu.supasoka.domain.model.DrmType
import org.json.JSONObject
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap

/**
 * Resolves `embed.php?app=<n>&key=<k>` players (e.g. sokamax.live) via
 * `player.php?app=&key=&api=1` → { mpdPath, licenseUrl, authXmlToken }.
 *
 * authXmlToken must be sent as HTTP header `nv-authorizations` on the Widevine
 * license request — without it the license call fails and the player spins.
 */
object EmbedApiPlaybackResolver {
    private const val TAG = "EmbedApiResolver"
    private val PACKAGE_NAMES = listOf(
        "com.ayubu.supasoka",
        "com.washatv",
        "com.nurhd.tv",
    )
    private const val CACHE_TTL_MS = 60_000L
    private const val TIMEOUT_MS = 4_000

    private data class CacheEntry(
        val resolved: GatewayPlaybackResolver.Resolved,
        val expiresAtMs: Long,
    )

    private val cache = ConcurrentHashMap<String, CacheEntry>()

    fun isEmbedApiPlayer(playerUrl: String): Boolean {
        val trimmed = playerUrl.trim()
        if (trimmed.isEmpty()) return false
        return try {
            val uri = Uri.parse(trimmed)
            val path = (uri.path ?: "").lowercase()
            if (!path.endsWith("/embed.php") && path != "embed.php") return false
            val app = uri.getQueryParameter("app")?.trim().orEmpty()
            val key = uri.getQueryParameter("key")?.trim().orEmpty()
            app.isNotEmpty() && key.isNotEmpty()
        } catch (_: Exception) {
            false
        }
    }

    fun resolve(playerUrl: String): GatewayPlaybackResolver.Resolved? {
        val url = playerUrl.trim()
        if (!isEmbedApiPlayer(url)) return null

        val now = System.currentTimeMillis()
        cache[url]?.let { entry ->
            if (entry.expiresAtMs > now) {
                Log.d(TAG, "Embed API cache hit")
                return entry.resolved
            }
            cache.remove(url)
        }

        val uri = Uri.parse(url)
        val scheme = uri.scheme?.takeIf { it.isNotBlank() } ?: "https"
        val host = uri.host?.takeIf { it.isNotBlank() } ?: return null
        val port = when (val p = uri.port) {
            -1, 80, 443 -> ""
            else -> ":$p"
        }
        val origin = "$scheme://$host$port"
        val app = uri.getQueryParameter("app")!!.trim()
        val key = uri.getQueryParameter("key")!!.trim()
        val apiUrl = "$origin/player.php?app=$app&key=$key&api=1"

        Log.i(TAG, "Resolving embed API player: ${url.take(80)}")

        var data: JSONObject? = null
        for (packageName in PACKAGE_NAMES) {
            val hdrs = mapOf(
                "User-Agent" to
                    "Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) " +
                        "Chrome/90.0.4430.91 Mobile Safari/537.36",
                "Accept" to "application/json",
                "X-Requested-With" to packageName,
                "Referer" to "$origin/",
            )
            val attempt = fetchJson(apiUrl, hdrs) ?: continue
            data = attempt
            val stream = attempt.optString("mpdPath").trim()
            if (attempt.optBoolean("success", false) && stream.isNotEmpty()) break
            val err = attempt.optString("error").ifBlank { attempt.optString("message") }
            Log.w(TAG, "Embed API package=$packageName rejected: ${err.take(80)}")
        }
        val payload = data
        if (payload == null || !payload.optBoolean("success", false)) {
            val err = payload?.optString("error").orEmpty().ifBlank {
                payload?.optString("message").orEmpty()
            }
            Log.e(TAG, "Embed API resolver: no stream (error=${err.take(120)})")
            return null
        }
        val streamUrl = payload.optString("mpdPath").trim()
        if (streamUrl.isEmpty()) {
            Log.e(TAG, "Embed API resolver: missing mpdPath")
            return null
        }

        val licenseUrl = payload.optString("licenseUrl").trim()
        val authXmlToken = payload.optString("authXmlToken").trim()
        val isHls = streamUrl.lowercase().contains(".m3u8")
        val playbackHeaders = LinkedHashMap<String, String>().apply {
            put("User-Agent", "ExoPlayer")
            put("Referer", "$origin/")
            if (authXmlToken.isNotEmpty()) {
                put("nv-authorizations", authXmlToken)
            }
        }

        val resolved = GatewayPlaybackResolver.Resolved(
            streamUrl = streamUrl,
            licenseUrl = licenseUrl,
            authToken = authXmlToken,
            clearKeyRaw = "",
            isHls = isHls,
            headers = playbackHeaders,
            drmType = if (licenseUrl.isNotEmpty()) DrmType.WIDEVINE else null,
        )
        cache[url] = CacheEntry(resolved, now + CACHE_TTL_MS)
        Log.i(TAG, "✅ Embed API resolved: ${streamUrl.take(96)}")
        return resolved
    }

    private fun fetchJson(apiUrl: String, headers: Map<String, String>): JSONObject? {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(apiUrl).openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = true
                connectTimeout = TIMEOUT_MS
                readTimeout = TIMEOUT_MS
                requestMethod = "GET"
                headers.forEach { (k, v) -> setRequestProperty(k, v) }
            }
            val code = connection.responseCode
            val stream: InputStream? =
                if (code in 200..299) connection.inputStream else connection.errorStream
            if (stream == null) {
                Log.e(TAG, "Embed API HTTP $code (no body)")
                return null
            }
            val body = stream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            if (code !in 200..299) {
                // sokamax answers 502 "...API limekataliwa (HTTP 429)" when upstream rate-limits.
                Log.e(TAG, "Embed API HTTP $code body=${body.take(160)}")
                return try {
                    JSONObject(body)
                } catch (_: Exception) {
                    null
                }
            }
            JSONObject(body)
        } catch (e: Exception) {
            Log.e(TAG, "Embed API resolver failed: ${e.javaClass.simpleName}: ${e.message}")
            null
        } finally {
            connection?.disconnect()
        }
    }
}
