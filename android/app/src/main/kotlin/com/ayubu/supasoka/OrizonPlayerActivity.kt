package com.ayubu.supasoka

import android.content.pm.ActivityInfo
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.annotation.OptIn
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import com.ayubu.supasoka.domain.model.DrmType
import com.ayubu.supasoka.domain.model.PlaybackState
import com.ayubu.supasoka.domain.model.PlayerMode
import com.ayubu.supasoka.domain.model.StreamQuality
import com.ayubu.supasoka.domain.model.StreamSession
import com.ayubu.supasoka.player.GatewayPlaybackResolver
import com.ayubu.supasoka.player.OrizonPlayerFactory
import com.ayubu.supasoka.player.PlaybackPreferences
import com.ayubu.supasoka.player.OrizonStreamClient
import com.ayubu.supasoka.player.StreamFormatSniffer
import com.ayubu.supasoka.player.StreamSessionBuilder
import com.ayubu.supasoka.player.StreamUrlClassifier
import com.ayubu.supasoka.player.OrizonWebViewEngine
import org.json.JSONArray
import java.util.concurrent.Executors

/**
 * Orizon TV landscape player with format retry + WebView failover for gateway pages.
 */
@OptIn(UnstableApi::class)
class OrizonPlayerActivity : AppCompatActivity() {

    companion object {
        private const val TAG = "OrizonPlayer"
        private const val MAX_SAME_FORMAT_RETRIES = 4
        private const val MAX_PLAYLIST_RESET_RELOADS = 8
        private const val MAX_LIVE_EDGE_JUMPS = 6
        private const val MAX_NETWORK_RETRIES = 8
        private const val MAX_STALE_SEGMENT_RELOADS = 12
        private const val STALE_SEGMENT_RELOAD_MS = 1_200L
        /** Cycle order shown on the zoom chip. */
        private val ZOOM_MODES = listOf("normal", "fill", "stretched", "contain")
        private val QUALITY_OPTIONS = listOf("240p", "360p", "480p", "720p", "1080p")
    }

    private var player: ExoPlayer? = null
    private var webViewEngine: OrizonWebViewEngine? = null
    private lateinit var playerView: PlayerView
    private lateinit var webContainer: FrameLayout
    private lateinit var zoomChip: LinearLayout
    private lateinit var zoomLabel: TextView
    private lateinit var qualityChip: LinearLayout
    private lateinit var qualityLabel: TextView
    private lateinit var factory: OrizonPlayerFactory
    private lateinit var session: StreamSession
    private lateinit var loadingView: View
    /** Original embed URL kept for WebView failover after gateway resolve. */
    private var gatewayFallbackUrl: String = ""
    private val resolveExecutor = Executors.newSingleThreadExecutor()
    private var playbackPreferences = PlaybackPreferences.current()
    private var zoomMode: String = "contain"

    private val formatQueue = ArrayDeque<OrizonPlayerFactory.Format>()
    private val fallbackUrls = ArrayDeque<String>()
    private var handlingError = false
    private var activeFormat = OrizonPlayerFactory.Format.HLS
    private var playbackProven = false
    private var sameFormatRetries = 0
    private var playlistResetReloads = 0
    private var liveEdgeJumps = 0
    private var networkRetries = 0
    private var staleSegmentReloads = 0
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (CaptureProtection.findEnabledCaptureApps(this).isNotEmpty()) {
            finish()
            return
        }
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        WindowCompat.setDecorFitsSystemWindows(window, false)
        applyImmersiveFullscreen()
        enableScreenshotBlocking()
        setContentView(R.layout.activity_orizon_player)

        val extras = intent.extras
        if (extras == null) {
            finish()
            return
        }
        session = try {
            StreamSessionBuilder.fromFlutterBundle(extras)
        } catch (e: Exception) {
            Log.e(TAG, "Invalid playback bundle", e)
            showUnavailableAndFinish()
            return
        }
        if (session.mpdUrl.isEmpty()) {
            showUnavailableAndFinish()
            return
        }

        parseFallbackUrls(extras.getString("fallbackStreamsJson"))
        playbackPreferences = readPlaybackPreferences(extras)
        PlaybackPreferences.update(
            dataSaver = playbackPreferences.dataSaver,
            defaultQuality = playbackPreferences.defaultQuality,
            videoZoomMode = playbackPreferences.videoZoomMode,
        )
        factory = OrizonPlayerFactory(this)
        playerView = findViewById(R.id.player_view)
        webContainer = findViewById(R.id.webview_container)
        zoomChip = findViewById(R.id.zoom_chip)
        zoomLabel = findViewById(R.id.zoom_label)
        qualityChip = findViewById(R.id.quality_chip)
        qualityLabel = findViewById(R.id.quality_label)
        loadingView = findViewById(R.id.player_loading)
        zoomMode = normalizeZoomMode(playbackPreferences.videoZoomMode)
        applyZoomMode(zoomMode, announce = false)
        zoomChip.setOnClickListener { cycleZoom() }
        showQualityLabel(playbackPreferences.defaultQuality)
        qualityChip.setOnClickListener { showQualityPicker() }
        playerView.setKeepContentOnPlayerReset(true)
        // Always show spinner while preparing — WHEN_PLAYING stays black if
        // DRM/keys never reach STATE_BUFFERING.
        playerView.setShowBuffering(PlayerView.SHOW_BUFFERING_ALWAYS)
        playerView.keepScreenOn = true
        playerView.controllerAutoShow = true
        playerView.setShowPreviousButton(false)
        playerView.setShowNextButton(false)
        playerView.setShowFastForwardButton(false)
        playerView.setShowRewindButton(false)
        playerView.setShowSubtitleButton(false)
        playerView.setErrorMessageProvider { error: PlaybackException ->
            if (factory.isHlsPlaylistReset(error) || isBehindLiveWindow(error) || isStaleSegment(error)) {
                android.util.Pair(0, "")
            } else {
                android.util.Pair(0, getString(R.string.channel_unavailable_message))
            }
        }
        // Device back always leaves the player (do not navigate WebView history).
        onBackPressedDispatcher.addCallback(
            this,
            object : OnBackPressedCallback(true) {
                override fun handleOnBackPressed() {
                    leavePlayer()
                }
            },
        )

        // Draw the player screen (black + spinner) NOW; build ExoPlayer / DRM / start loading on
        // the next loop turn so the window appears instantly instead of after the heavy setup.
        mainHandler.post { beginPlayback() }
    }

    private fun showLoading() {
        if (::loadingView.isInitialized) loadingView.visibility = View.VISIBLE
    }

    private fun hideLoading() {
        if (::loadingView.isInitialized) loadingView.visibility = View.GONE
    }

    /**
     * Direct files start at once. Page links (embed.php, player.php, stream.php,
     * html) are turned into an m3u8/mpd/mp4 first so the screen is not left on
     * the website's own spinner. Extension-less links are content-sniffed so
     * Exo's very first attempt uses the right parser.
     */
    private fun beginPlayback() {
        if (isFinishing) return
        val url = session.mpdUrl
        val classified = factory.lockedFormat(url) ?: factory.classify(url)
        Log.i(TAG, "open classified=$classified url=${safeUrlForLogs(url)}")
        if (classified == OrizonPlayerFactory.Format.GATEWAY ||
            StreamUrlClassifier.needsWebPlayer(url)
        ) {
            resolveGatewayThenPlay()
            return
        }
        // Warm TCP + TLS to the stream host while the player is being built.
        OrizonStreamClient.preconnect(url)
        if (factory.needsProbe(url)) {
            factory.detectFormatAsync(session) { sniffed ->
                if (isFinishing) return@detectFormatAsync
                Log.i(TAG, "sniffed format=$sniffed url=${safeUrlForLogs(session.mpdUrl)}")
                val format = if (sniffed == OrizonPlayerFactory.Format.GATEWAY) {
                    OrizonPlayerFactory.Format.HLS
                } else {
                    sniffed
                }
                enqueueFormats(format)
                startExo(format)
            }
            return
        }
        enqueueFormats(classified)
        startExo(classified)
    }

    /**
     * Embed/gateway: resolve player.php JSON / HTML → ExoPlayer.
     * WebView (original embed page) is the last resort only.
     */
    private fun resolveGatewayThenPlay() {
        val embedUrl = session.mpdUrl
        gatewayFallbackUrl = embedUrl
        Log.i(TAG, "gateway resolve… url=${safeUrlForLogs(embedUrl)}")
        // Build the player while the network resolve runs, so Exo is ready the moment the
        // stream URL arrives (decoder/renderer setup no longer adds to the wait).
        mainHandler.post {
            if (!isFinishing && player == null && webViewEngine == null) {
                try {
                    ensurePlayer()
                } catch (e: Exception) {
                    Log.w(TAG, "pre-create player failed: ${e.message}")
                }
            }
        }
        val base = session
        resolveExecutor.execute {
            val resolved = try {
                GatewayPlaybackResolver.resolve(base)
            } catch (e: Exception) {
                Log.w(TAG, "gateway resolve failed: ${e.message}")
                null
            }
            val sniffed = if (resolved == null || resolved.streamUrl.isBlank()) {
                try {
                    StreamFormatSniffer.sniff(embedUrl, base.headers)
                } catch (e: Exception) {
                    Log.w(TAG, "Stream sniff error: ${e.message}")
                    null
                }
            } else {
                null
            }
            mainHandler.post {
                if (isFinishing) return@post
                if (resolved != null && resolved.streamUrl.isNotBlank()) {
                    session = GatewayPlaybackResolver.toStreamSession(base, resolved)
                    val fmt = formatFor(session.mpdUrl, resolved.isHls)
                    Log.i(TAG, "gateway resolved drm=${session.drmType} → Exo format=$fmt")
                    enqueueFormats(fmt)
                    startExo(fmt)
                    return@post
                }
                if (sniffed != null) {
                    Log.i(TAG, "Sniffed media format=$sniffed")
                    enqueueFormats(sniffed)
                    startExo(sniffed)
                    return@post
                }
                Log.w(TAG, "gateway resolve empty → WebView fallback")
                startWebView()
            }
        }
    }

    private fun formatFor(url: String, preferHls: Boolean): OrizonPlayerFactory.Format {
        factory.lockedFormat(url)?.let { return it }
        if (preferHls) return OrizonPlayerFactory.Format.HLS
        val classified = factory.classify(url)
        return if (classified == OrizonPlayerFactory.Format.GATEWAY) {
            OrizonPlayerFactory.Format.HLS
        } else {
            classified
        }
    }

    private fun readPlaybackPreferences(extras: Bundle): PlaybackPreferences {
        val dataSaver = extras.getBoolean("dataSaver")
        val defaultQuality = extras.getString("defaultQuality")?.trim().orEmpty().ifEmpty { "480p" }
        val zoom = extras.getString("videoZoomMode")?.lowercase()?.trim().orEmpty().ifEmpty { "contain" }
        return PlaybackPreferences(
            dataSaver = dataSaver,
            defaultQuality = defaultQuality,
            videoZoomMode = zoom,
        )
    }

    private fun normalizeZoomMode(raw: String): String {
        return when (raw.lowercase().trim()) {
            "fill", "cover", "zoom" -> "fill"
            "stretched", "stretch" -> "stretched"
            "normal", "fit" -> "normal"
            "contain" -> "contain"
            else -> "contain"
        }
    }

    private fun showQualityPicker() {
        val current = normalizeQuality(playbackPreferences.defaultQuality)
        val checked = QUALITY_OPTIONS.indexOf(current).let { if (it < 0) QUALITY_OPTIONS.indexOf("480p") else it }
        AlertDialog.Builder(this)
            .setTitle(R.string.player_video_quality)
            .setSingleChoiceItems(QUALITY_OPTIONS.toTypedArray(), checked) { dialog, which ->
                applyQuality(QUALITY_OPTIONS[which])
                dialog.dismiss()
            }
            .show()
    }

    private fun normalizeQuality(raw: String): String {
        return when (raw.lowercase().trim()) {
            "240", "240p" -> "240p"
            "360", "360p" -> "360p"
            "480", "480p", "" -> "480p"
            "720", "720p" -> "720p"
            "1080", "1080p" -> "1080p"
            "auto" -> "auto"
            else -> "480p"
        }
    }

    private fun showQualityLabel(quality: String) {
        val label = normalizeQuality(quality)
        qualityLabel.text = if (label == "auto") {
            getString(R.string.player_video_quality)
        } else {
            getString(R.string.player_video_quality_value, label)
        }
    }

    private fun applyQuality(quality: String) {
        val label = normalizeQuality(quality)
        playbackPreferences = playbackPreferences.copy(defaultQuality = label)
        PlaybackPreferences.update(
            dataSaver = playbackPreferences.dataSaver,
            defaultQuality = label,
            videoZoomMode = playbackPreferences.videoZoomMode,
        )
        showQualityLabel(label)
        player?.let { applyTrackQuality(it) }
        webViewEngine?.setQuality(streamQualityFor(label), fromUser = true)
        Toast.makeText(this, qualityLabel.text, Toast.LENGTH_SHORT).show()
    }

    private fun streamQualityFor(quality: String): StreamQuality {
        return when (normalizeQuality(quality)) {
            "240p" -> StreamQuality.QUALITY_240P
            "360p" -> StreamQuality.QUALITY_360P
            "720p" -> StreamQuality.QUALITY_720P
            "1080p" -> StreamQuality.QUALITY_1080P
            "auto" -> StreamQuality.AUTO
            else -> StreamQuality.QUALITY_480P
        }
    }

    private fun applyTrackQuality(exo: ExoPlayer) {
        val selector = exo.trackSelector as? DefaultTrackSelector ?: return
        selector.parameters = selector.buildUponParameters()
            .setMaxVideoSize(Int.MAX_VALUE, playbackPreferences.maxVideoHeight())
            .setMaxVideoBitrate(playbackPreferences.maxVideoBitrate())
            .setForceHighestSupportedBitrate(false)
            .build()
    }

    private fun cycleZoom() {
        val idx = ZOOM_MODES.indexOf(zoomMode).let { if (it < 0) 0 else it }
        val next = ZOOM_MODES[(idx + 1) % ZOOM_MODES.size]
        applyZoomMode(next, announce = true)
    }

    private fun applyZoomMode(mode: String, announce: Boolean) {
        zoomMode = normalizeZoomMode(mode)
        playbackPreferences = playbackPreferences.copy(videoZoomMode = zoomMode)
        PlaybackPreferences.update(
            dataSaver = playbackPreferences.dataSaver,
            defaultQuality = playbackPreferences.defaultQuality,
            videoZoomMode = zoomMode,
        )
        // Distinct Exo modes: normal≈height-fit, contain=letterbox, fill=crop, stretch=distort.
        playerView.resizeMode = when (zoomMode) {
            "fill" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            "stretched" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            "normal" -> AspectRatioFrameLayout.RESIZE_MODE_FIXED_HEIGHT
            else -> AspectRatioFrameLayout.RESIZE_MODE_FIT // contain
        }
        webViewEngine?.setZoomMode(zoomMode)
        zoomLabel.setText(
            when (zoomMode) {
                "fill" -> R.string.zoom_fill
                "stretched" -> R.string.zoom_stretched
                "normal" -> R.string.zoom_normal
                else -> R.string.zoom_contain
            },
        )
        if (announce) {
            Toast.makeText(this, zoomLabel.text, Toast.LENGTH_SHORT).show()
        }
    }

    private fun enqueueFormats(first: OrizonPlayerFactory.Format) {
        formatQueue.clear()
        sameFormatRetries = 0
        playbackProven = false
        // A known playlist or file stays on that parser. Trying DASH on `#EXTM3U` stops the stream.
        if (factory.lockedFormat(session.mpdUrl) != null) return
        val rest = listOf(
            OrizonPlayerFactory.Format.HLS,
            OrizonPlayerFactory.Format.DASH,
            OrizonPlayerFactory.Format.PROGRESSIVE,
        ).filter { it != first }
        formatQueue.addAll(rest)
    }

    private fun startExo(format: OrizonPlayerFactory.Format, soft: Boolean = false) {
        handlingError = false
        activeFormat = format
        try {
            val exo = ensurePlayer()
            playerView.visibility = View.VISIBLE
            webContainer.visibility = View.GONE
            showLoading()
            if (!soft && exo.mediaItemCount > 0) {
                exo.stop()
                exo.clearMediaItems()
            }
            factory.play(exo, session, format)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start Exo format=$format", e)
            retryOrFail()
        }
    }

    /** Creates the ExoPlayer + listeners once; safe to call early (pre-create during resolve). */
    private fun ensurePlayer(): ExoPlayer {
        player?.let { return it }
        return factory.createPlayer(
            session.preferredAudioLanguage,
            playbackPreferences,
        ).also { created ->
            created.addListener(object : Player.Listener {
                    override fun onPlaybackStateChanged(playbackState: Int) {
                        if (playbackState == Player.STATE_READY) {
                            hideLoading()
                            playbackProven = true
                            sameFormatRetries = 0
                            playlistResetReloads = 0
                            liveEdgeJumps = 0
                            networkRetries = 0
                            staleSegmentReloads = 0
                            // Picture already came from this parser. DASH on an m3u8 body stops it.
                            formatQueue.clear()
                        }
                    }

                    override fun onPlayerError(error: PlaybackException) {
                        handlePlaybackError(error)
                    }
            })
            player = created
            playerView.player = created
        }
    }

    private fun startWebView() {
        handlingError = false
        // After a gateway resolve, the session URL is the direct manifest. The page that
        // produced it is the only thing a WebView can actually render.
        if (gatewayFallbackUrl.isNotBlank() && gatewayFallbackUrl != session.mpdUrl) {
            session = session.copy(
                mpdUrl = gatewayFallbackUrl,
                licenseUrl = "",
                drmType = DrmType.NONE,
                drmData = session.drmData.copy(keys = emptyList()),
                playerMode = PlayerMode.WEB,
            )
        }
        Log.i(TAG, "failover → WebView url=${safeUrlForLogs(session.mpdUrl)}")
        hideLoading()
        try {
            playerView.player = null
            player?.release()
            player = null
            playerView.visibility = View.GONE
            webContainer.visibility = View.VISIBLE
            webViewEngine?.release()
            val engine = OrizonWebViewEngine(
                context = this,
                onPlaybackStateChanged = { state ->
                    if (state == PlaybackState.ENDED) showUnavailableAndFinish()
                },
                onError = { err ->
                    Log.e(TAG, "WebView error $err")
                    showUnavailableAndFinish()
                },
            )
            engine.initialize(session)
            val web = engine.getWebView()
            if (web != null) {
                (web.parent as? ViewGroup)?.removeView(web)
                webContainer.removeAllViews()
                webContainer.addView(
                    web,
                    FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT,
                    ),
                )
            }
            webViewEngine = engine
            engine.setZoomMode(zoomMode)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start WebView", e)
            showUnavailableAndFinish()
        }
    }

    private fun handlePlaybackError(error: PlaybackException) {
        if (isFinishing || handlingError) return
        if (isBehindLiveWindow(error)) {
            recoverLiveEdge()
            return
        }
        if (isStaleSegment(error)) {
            recoverStaleSegment()
            return
        }
        if (factory.isHlsPlaylistReset(error)) {
            if (playlistResetReloads < MAX_PLAYLIST_RESET_RELOADS) {
                playlistResetReloads += 1
                handlingError = true
                Log.w(TAG, "Live HLS playlist restarted — reloading ($playlistResetReloads)")
                startExo(activeFormat, soft = true)
                return
            }
        }
        if (isNetworkFailure(error) && networkRetries < MAX_NETWORK_RETRIES) {
            networkRetries += 1
            val delayMs = (1_500L * networkRetries).coerceAtMost(10_000L)
            handlingError = true
            Log.w(TAG, "No network — retry $networkRetries in ${delayMs}ms (${error.cause?.message})")
            mainHandler.postDelayed({
                if (isFinishing) return@postDelayed
                startExo(activeFormat, soft = true)
            }, delayMs)
            return
        }
        handlingError = true
        Log.e(
            TAG,
            "Playback error ${error.errorCode} url=${safeUrlForLogs(session.mpdUrl)} cause=${error.cause?.message}",
            error,
        )
        retryOrFail(isHttpAccessError(error))
    }

    private fun isBehindLiveWindow(error: PlaybackException): Boolean {
        if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) return true
        return generateSequence(error.cause) { it.cause }
            .any { it.javaClass.simpleName == "BehindLiveWindowException" }
    }

    /** The live playlist moved on. Jump to the current edge instead of changing parser. */
    private fun recoverLiveEdge() {
        val exo = player
        if (exo != null && liveEdgeJumps < MAX_LIVE_EDGE_JUMPS) {
            liveEdgeJumps += 1
            handlingError = true
            Log.w(TAG, "behind live window — seeking to live edge ($liveEdgeJumps)")
            mainHandler.post {
                if (isFinishing) return@post
                val current = player ?: return@post
                handlingError = false
                current.seekToDefaultPosition()
                current.prepare()
                current.playWhenReady = true
            }
            return
        }
        if (sameFormatRetries < MAX_SAME_FORMAT_RETRIES) {
            sameFormatRetries += 1
            liveEdgeJumps = 0
            Log.w(TAG, "behind live window — reloading $activeFormat attempt=$sameFormatRetries")
            formatQueue.clear()
            startExo(activeFormat)
            return
        }
        handlingError = true
        showUnavailableAndFinish()
    }

    private fun isNetworkFailure(error: PlaybackException): Boolean {
        if (error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED ||
            error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT
        ) {
            return true
        }
        return generateSequence(error.cause) { it.cause }.any { cause ->
            cause is java.net.UnknownHostException ||
                cause is java.net.ConnectException ||
                cause is java.net.NoRouteToHostException ||
                cause is java.net.SocketException
        }
    }

    /** Live CDNs rotate hosts. A 404 is an expired segment, not a denied channel. */
    private fun isStaleSegment(error: PlaybackException): Boolean {
        val message = generateSequence(error.cause) { it.cause }
            .mapNotNull { it.message?.lowercase() }
            .joinToString(" ")
        if (!message.contains("response code: 404") && !message.contains("response code: 410")) {
            return false
        }
        return error.errorCode == PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS ||
            message.contains("response code:")
    }

    private fun recoverStaleSegment() {
        if (staleSegmentReloads >= MAX_STALE_SEGMENT_RELOADS) {
            handlingError = true
            Log.w(TAG, "segment 404 persisted — giving up")
            retryOrFail(false)
            return
        }
        staleSegmentReloads += 1
        handlingError = true
        Log.w(TAG, "segment 404 — refreshing playlist ($staleSegmentReloads)")
        mainHandler.postDelayed({
            if (isFinishing) return@postDelayed
            startExo(activeFormat)
        }, STALE_SEGMENT_RELOAD_MS)
    }

    private fun isHttpAccessError(error: PlaybackException): Boolean {
        val message = generateSequence(error.cause) { it.cause }
            .mapNotNull { it.message?.lowercase() }
            .joinToString(" ")
        return message.contains("response code: 403") ||
            message.contains("response code: 401")
    }

    private fun retryOrFail(httpAccessError: Boolean = false) {
        val locked = factory.lockedFormat(session.mpdUrl)
        if (locked != null || playbackProven) {
            val format = locked ?: activeFormat
            if (sameFormatRetries < MAX_SAME_FORMAT_RETRIES) {
                sameFormatRetries += 1
                Log.w(TAG, "reload format=$format attempt=$sameFormatRetries")
                startExo(format)
                return
            }
            Log.w(TAG, "format=$format exhausted — not switching parser")
        } else {
            if (httpAccessError) {
                formatQueue.clear()
                Log.w(TAG, "HTTP access error — skip format retries")
            }
            val nextFormat = formatQueue.removeFirstOrNull()
            if (nextFormat != null) {
                Log.w(TAG, "retry format=$nextFormat")
                startExo(nextFormat)
                return
            }
        }
        val nextUrl = fallbackUrls.removeFirstOrNull()
        if (nextUrl != null) {
            Log.w(TAG, "retry fallback url=${safeUrlForLogs(nextUrl)}")
            session = session.copy(mpdUrl = nextUrl)
            val classified = factory.lockedFormat(nextUrl) ?: factory.classify(nextUrl)
            if (classified == OrizonPlayerFactory.Format.GATEWAY ||
                StreamUrlClassifier.needsWebPlayer(nextUrl)
            ) {
                resolveGatewayThenPlay()
            } else {
                enqueueFormats(classified)
                startExo(classified)
            }
            return
        }
        // Resolved gateway stream exhausted → show the original embed page as the last resort.
        if (webViewEngine == null &&
            (gatewayFallbackUrl.isNotBlank() ||
                factory.classify(session.mpdUrl) == OrizonPlayerFactory.Format.GATEWAY)
        ) {
            startWebView()
            return
        }
        showUnavailableAndFinish()
    }

    private fun parseFallbackUrls(json: String?) {
        if (json.isNullOrBlank()) return
        try {
            val arr = JSONArray(json)
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val url = obj.optString("url").trim()
                if (url.isNotEmpty() && url != session.mpdUrl) fallbackUrls.add(url)
            }
        } catch (e: Exception) {
            Log.w(TAG, "fallbackStreamsJson parse failed", e)
        }
    }

    override fun onPause() {
        super.onPause()
        player?.pause()
        webViewEngine?.pause()
    }

    override fun onResume() {
        super.onResume()
        if (CaptureProtection.findEnabledCaptureApps(this).isNotEmpty()) {
            player?.pause()
            finish()
            return
        }
        applyImmersiveFullscreen()
        player?.play()
        webViewEngine?.play()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) applyImmersiveFullscreen()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
        resolveExecutor.shutdownNow()
        try {
            playerView.player = null
        } catch (_: Exception) {
        }
        try {
            player?.release()
        } catch (_: Exception) {
        }
        player = null
        try {
            webViewEngine?.release()
        } catch (_: Exception) {
        }
        webViewEngine = null
        super.onDestroy()
    }

    private fun leavePlayer() {
        if (isFinishing) return
        try {
            setResult(RESULT_OK)
        } catch (_: Exception) {
        }
        try {
            playerView.player = null
            player?.stop()
            player?.release()
        } catch (_: Exception) {
        }
        player = null
        try {
            webViewEngine?.release()
        } catch (_: Exception) {
        }
        webViewEngine = null
        finish()
    }

    private fun applyImmersiveFullscreen() {
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.hide(WindowInsetsCompat.Type.systemBars())
        controller.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        window.decorView.systemUiVisibility = (
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_FULLSCREEN
                or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            )
    }

    private fun showUnavailableAndFinish() {
        if (isFinishing) return
        try {
            val msg = getString(R.string.channel_unavailable_message)
                .ifBlank { "Channel haipatikani sasa." }
            AlertDialog.Builder(this)
                .setMessage(msg)
                .setPositiveButton(R.string.ok_understood) { _, _ -> leavePlayer() }
                .setOnCancelListener { leavePlayer() }
                .setCancelable(true)
                .show()
        } catch (_: Exception) {
            leavePlayer()
        }
    }
}
