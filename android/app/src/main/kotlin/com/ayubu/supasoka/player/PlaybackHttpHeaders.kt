package com.ayubu.supasoka.player

import android.net.Uri

/** Mirrors Dart [playback_http_headers.dart]. */
object PlaybackHttpHeaders {
    private const val APP_PACKAGE = "com.ayubu.supasoka"
    const val USER_AGENT =
        "Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.6723.107 Mobile Safari/537.36"

    private val appIdentityHeaderNames = listOf(
        "X-Requested-With",
        "x-package-id",
        "x-app-package",
        "X-Package-Name",
    )

    private val browserOnlyHeaders = setOf(
        "sec-fetch-dest",
        "sec-fetch-mode",
        "sec-fetch-site",
        "sec-fetch-user",
        "upgrade-insecure-requests",
        "sec-ch-ua",
        "sec-ch-ua-mobile",
        "sec-ch-ua-platform",
    )
    private val transportManagedHeaders = setOf(
        "connection",
        "keep-alive",
        "proxy-connection",
        "te",
        "trailer",
        "transfer-encoding",
        "upgrade",
    )
    private val gatewayPageHosts = listOf("mpilalivetv", "sokamax")
    private val ipv4Host = Regex("""^\d{1,3}(?:\.\d{1,3}){3}$""")

    private val iptvPortPath = Regex(
        """^https?://[^/]+:\d{2,5}/(live|stream|play|hls|iptv|channel|ch)/""",
        RegexOption.IGNORE_CASE,
    )
    private val iptvPortTriple = Regex(
        """^https?://[^/]+:\d{2,5}/[^/]+/[^/]+/[^/?#]+$""",
        RegexOption.IGNORE_CASE,
    )
    private val iptvHostPath = Regex(
        """^https?://[^/]+/(live|stream|play|hls|iptv|channel|ch)/[^/?#]+""",
        RegexOption.IGNORE_CASE,
    )

    fun isDirectMediaUrl(rawUrl: String): Boolean {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return false
        if (trimmed.contains(".php", ignoreCase = true)) return false
        if (CdnTokenHeaders.isTokenizedCdnUrl(trimmed)) return false
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return false
        val path = uri.path?.lowercase().orEmpty()
        if (path.endsWith(".m3u8") ||
            path.endsWith(".m3u") ||
            path.endsWith(".mpd") ||
            path.endsWith(".mp4") ||
            path.endsWith(".m4v") ||
            path.endsWith(".ts") ||
            path.endsWith(".mkv") ||
            path.endsWith(".webm")
        ) {
            return true
        }
        if (isLikelyIptvLiveUrl(trimmed)) return true
        val scheme = uri.scheme?.lowercase().orEmpty()
        if (scheme == "http" && !isDocumentPath(path)) return true
        return false
    }

    fun defaultsForUrl(rawUrl: String): Map<String, String> {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return emptyMap()
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return emptyMap()
        if (uri.scheme.isNullOrBlank() || uri.host.isNullOrBlank()) return emptyMap()
        if (!uri.scheme.equals("http", ignoreCase = true) &&
            !uri.scheme.equals("https", ignoreCase = true)
        ) {
            return emptyMap()
        }

        if (isDirectMediaUrl(trimmed)) {
            val headers = linkedMapOf(
                "User-Agent" to USER_AGENT,
                "Accept" to "*/*",
                "Accept-Language" to "en-US,en;q=0.9,sw;q=0.8",
            )
            if (uri.scheme.equals("http", ignoreCase = true)) {
                headers["X-Requested-With"] = APP_PACKAGE
            }
            return headers
        }

        val port = when (uri.port) {
            -1, 80, 443 -> ""
            else -> ":${uri.port}"
        }
        val cdnOrigin = "${uri.scheme}://${uri.host}$port"
        val tokenPair = CdnTokenHeaders.refererOriginForUrl(trimmed)
        val referer = tokenPair?.first ?: "$cdnOrigin/"
        val origin = tokenPair?.second ?: cdnOrigin

        val headers = linkedMapOf(
            "Referer" to referer,
            "Origin" to origin,
            "User-Agent" to USER_AGENT,
            "Accept-Language" to "en-US,en;q=0.9,sw;q=0.8",
            "Accept" to
                "text/html,application/xhtml+xml,application/xml;q=0.9," +
                "application/dash+xml,application/vnd.apple.mpegurl;q=0.8,*/*;q=0.7",
        )
        val lower = trimmed.lowercase()
        if (lower.contains(".php") ||
            lower.contains(".html") ||
            lower.contains(".htm") ||
            lower.contains("/embed/") ||
            lower.contains("/gateway/") ||
            lower.contains("/player/") ||
            lower.contains("/play/")
        ) {
            headers["X-Requested-With"] = APP_PACKAGE
        }
        return headers
    }

    fun merge(sessionHeaders: Map<String, String>, streamUrl: String): LinkedHashMap<String, String> {
        val merged = LinkedHashMap<String, String>()
        fun putHeader(rawName: String, rawValue: String) {
            val name = canonicalName(rawName.trim())
            val value = rawValue.trim()
            if (name.isEmpty() || value.isEmpty()) return
            merged.keys.firstOrNull { it.equals(name, ignoreCase = true) }?.let(merged::remove)
            merged[name] = value
        }
        defaultsForUrl(streamUrl).forEach(::putHeader)
        sessionHeaders.forEach(::putHeader)
        val lower = streamUrl.lowercase()
        val requiresAppMarker = lower.contains(".php") ||
            lower.contains(".html") ||
            lower.contains(".htm") ||
            lower.contains("/embed/") ||
            lower.contains("/gateway/") ||
            lower.contains("/player/") ||
            lower.contains("/play/")
        val httpMediaRequiresAppMarker =
            isDirectMediaUrl(streamUrl) &&
                runCatching { Uri.parse(streamUrl.trim()).scheme.equals("http", ignoreCase = true) }
                    .getOrDefault(false)
        val providedIdentityHeaders = sessionHeaders.keys.filter { name ->
            appIdentityHeaderNames.any { it.equals(name, ignoreCase = true) }
        }
        val enforcedIdentityHeaders = when {
            requiresAppMarker -> appIdentityHeaderNames
            httpMediaRequiresAppMarker -> providedIdentityHeaders + "X-Requested-With"
            else -> providedIdentityHeaders
        }
        enforcedIdentityHeaders.forEach { name -> putHeader(name, APP_PACKAGE) }
        if (isDirectMediaUrl(streamUrl)) {
            val drop = merged.keys.filter {
                it.lowercase() in browserOnlyHeaders ||
                    it.lowercase() in transportManagedHeaders
            }
            drop.forEach { merged.remove(it) }
            val host = runCatching { Uri.parse(streamUrl.trim()).host }.getOrNull()
                ?.lowercase()
                .orEmpty()
            if (host.isNotEmpty()) {
                val originKey = merged.keys.firstOrNull { it.equals("Origin", ignoreCase = true) }
                val refererKey = merged.keys.firstOrNull { it.equals("Referer", ignoreCase = true) }
                val hasExplicitOrigin = sessionHeaders.keys.any { it.equals("Origin", ignoreCase = true) }
                val hasExplicitReferer = sessionHeaders.keys.any { it.equals("Referer", ignoreCase = true) }
                if (!hasExplicitOrigin && originKey != null && merged[originKey].orEmpty().lowercase().contains(host)) {
                    merged.remove(originKey)
                }
                if (!hasExplicitReferer && refererKey != null && merged[refererKey].orEmpty().lowercase().contains(host)) {
                    merged.remove(refererKey)
                }
            }
            merged["Accept"] = "*/*"
        }
        // Always re-apply sessionHeaders to ensure explicit admin headers take absolute precedence
        sessionHeaders.forEach { (name, value) ->
            if (enforcedIdentityHeaders.none { it.equals(name, ignoreCase = true) }) {
                putHeader(name, value)
            }
        }
        enforcedIdentityHeaders.forEach { name -> putHeader(name, APP_PACKAGE) }
        putHeader("User-Agent", merged["User-Agent"] ?: USER_AGENT)
        if (isDirectMediaUrl(streamUrl)) {
            val host = runCatching { Uri.parse(streamUrl.trim()).host }
                .getOrNull()
                ?.lowercase()
                .orEmpty()
            if (host.isNotEmpty() && !ipv4Host.matches(host)) {
                val gatewayHeaders = merged.entries
                    .filter { (name, value) ->
                        (name.equals("Referer", ignoreCase = true) ||
                            name.equals("Origin", ignoreCase = true)) &&
                            isGatewayPageHeader(value)
                    }
                    .map { it.key }
                gatewayHeaders.forEach(merged::remove)
            }
            merged.keys.filter { it.lowercase() in transportManagedHeaders }
                .forEach(merged::remove)
        }
        return merged
    }

    private fun isGatewayPageHeader(value: String): Boolean {
        val host = runCatching { Uri.parse(value.trim()).host }
            .getOrNull()
            ?.lowercase()
            .orEmpty()
        return host.isNotEmpty() && gatewayPageHosts.any { host.contains(it) }
    }

    private fun isLikelyIptvLiveUrl(url: String): Boolean {
        val base = url.split('#').first()
        return iptvPortPath.containsMatchIn(base) ||
            iptvPortTriple.containsMatchIn(base) ||
            iptvHostPath.containsMatchIn(base)
    }

    private fun isDocumentPath(path: String): Boolean {
        return path.endsWith(".html") ||
            path.endsWith(".htm") ||
            path.endsWith(".asp") ||
            path.endsWith(".aspx") ||
            path.endsWith(".cgi") ||
            path.endsWith(".jsp")
    }

    private fun canonicalName(name: String): String = when (name.lowercase()) {
        "referer" -> "Referer"
        "origin" -> "Origin"
        "user-agent" -> "User-Agent"
        "accept" -> "Accept"
        "accept-language" -> "Accept-Language"
        "authorization" -> "Authorization"
        "nv-authorizations" -> "nv-authorizations"
        "content-type" -> "Content-Type"
        "connection" -> "Connection"
        "x-requested-with" -> "X-Requested-With"
        else -> name
    }
}
