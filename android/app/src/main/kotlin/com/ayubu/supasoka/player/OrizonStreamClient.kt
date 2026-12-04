package com.ayubu.supasoka.player

import android.net.Uri
import android.util.Log
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import com.ayubu.supasoka.ReachableNetwork
import okhttp3.ConnectionPool
import okhttp3.Dispatcher
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

/**
 * Stream HTTP stack recovered from Orizon TV 1.7.1 (`streamOkHttpClient` + OkHttpDataSource).
 */
object OrizonStreamClient {
    private const val TAG = "OrizonHttp"
    const val USER_AGENT =
        "Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36"

    private const val CONNECT_TIMEOUT_SEC = 10L
    // Live HTTP stays open. A short read timeout closes the socket during a
    // brief upstream pause and the player restarts — that is a scratch.
    private const val READ_TIMEOUT_SEC = 45L
    private const val WRITE_TIMEOUT_SEC = 30L

    val okHttpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .dns(ReachableNetwork.dns)
            .socketFactory(ReachableNetwork.socketFactory)
            .connectTimeout(CONNECT_TIMEOUT_SEC, TimeUnit.SECONDS)
            .readTimeout(READ_TIMEOUT_SEC, TimeUnit.SECONDS)
            .writeTimeout(WRITE_TIMEOUT_SEC, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            .followRedirects(true)
            .followSslRedirects(true)
            // Reuse sockets across playlist/segment fetches (no TLS handshake per segment).
            .connectionPool(ConnectionPool(10, 5, TimeUnit.MINUTES))
            .dispatcher(
                Dispatcher().apply {
                    maxRequests = 64
                    maxRequestsPerHost = 16
                },
            )
            .addInterceptor { chain ->
                val response = HlsPlaylistStitcher.maybeRewrite(chain.proceed(chain.request()))
                if (response.code != 404 && response.code != 410) return@addInterceptor response
                val replacement = HlsPlaylistStitcher.replacementForMissingSegment(chain.request())
                if (replacement == null) return@addInterceptor response
                response.close()
                replacement
            }
            .addNetworkInterceptor { chain ->
                val request = chain.request()
                val response = chain.proceed(request)
                val diagnosticHeaders = listOf(
                    "Server",
                    "Via",
                    "X-Cache",
                    "Content-Type",
                    "WWW-Authenticate",
                    "X-Amz-Cf-Pop",
                ).mapNotNull { name ->
                    response.header(name)?.let { value -> "$name=$value" }
                }.joinToString(" ")
                val tail = request.url.pathSegments.lastOrNull()?.take(40).orEmpty().ifEmpty { "/" }
                Log.i(
                    TAG,
                    "${request.method} ${request.url.scheme}://${request.url.host} " +
                        "tail=$tail -> ${response.code} " +
                        "refererHost=${headerHost(request.header("Referer"))} " +
                        "originHost=${headerHost(request.header("Origin"))} " +
                        diagnosticHeaders,
                )
                response
            }
            .build()
    }

    /**
     * Opens the TCP + TLS connection to the stream host ahead of time so the player's
     * first manifest request reuses it from the pool instead of paying the handshake.
     */
    fun preconnect(url: String) {
        val httpUrl = url.trim().toHttpUrlOrNull() ?: return
        if (httpUrl.scheme != "http" && httpUrl.scheme != "https") return
        warmExecutor.execute {
            try {
                val root = httpUrl.newBuilder().encodedPath("/").query(null).fragment(null).build()
                okHttpClient.newCall(Request.Builder().url(root).head().build())
                    .execute()
                    .close()
            } catch (_: Exception) {
                // Best effort only.
            }
        }
    }

    private val warmExecutor = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
        Thread(r, "orizon-preconnect").apply { isDaemon = true }
    }

    fun dataSourceFactory(headers: Map<String, String>): HttpDataSource.Factory {
        val userAgent = headers.entries
            .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
            ?.value
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: USER_AGENT
        return OkHttpDataSource.Factory(okHttpClient)
            .setUserAgent(userAgent)
            .setDefaultRequestProperties(headers)
    }

    private fun headerHost(raw: String?): String {
        if (raw.isNullOrBlank()) return "<missing>"
        val uri = runCatching { Uri.parse(raw) }.getOrNull() ?: return "<invalid>"
        val scheme = uri.scheme ?: return "<invalid>"
        val host = uri.host ?: return "<invalid>"
        return "$scheme://$host"
    }
}

