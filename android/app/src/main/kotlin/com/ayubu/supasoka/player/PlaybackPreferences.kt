package com.ayubu.supasoka.player

/** Viewer playback prefs pushed from Flutter settings (quality, zoom, data saver). */
data class PlaybackPreferences(
    val dataSaver: Boolean = false,
    /** Opens at 480p. The viewer can switch this from the player. */
    val defaultQuality: String = "480p",
    val videoZoomMode: String = "contain",
) {
    fun maxVideoHeight(): Int {
        val quality = defaultQuality.lowercase().trim()
        if (dataSaver && quality == "auto") return 360
        return when (quality) {
            "240p", "240" -> 240
            "360p", "360" -> 360
            "480p", "480", "" -> 480
            "720p", "720" -> 720
            "1080p", "1080" -> 1080
            // Auto still soft-caps — unbounded ABR leaps to 1080 and scratches audio.
            "auto" -> 720
            else -> 480
        }
    }

    /** Soft bitrate ceiling matched to [maxVideoHeight] so ABR cannot overshoot. */
    fun maxVideoBitrate(): Int {
        return when (maxVideoHeight()) {
            240 -> 600_000
            360 -> 1_200_000
            480 -> 2_000_000
            720 -> 3_500_000
            1080 -> 6_000_000
            else -> 2_000_000
        }
    }

    companion object {
        private var cached = PlaybackPreferences()

        fun update(
            dataSaver: Boolean,
            defaultQuality: String,
            videoZoomMode: String,
        ) {
            cached = PlaybackPreferences(
                dataSaver = dataSaver,
                defaultQuality = defaultQuality.ifBlank { "480p" },
                videoZoomMode = videoZoomMode.ifBlank { "contain" },
            )
        }

        fun current(): PlaybackPreferences = cached
    }
}
