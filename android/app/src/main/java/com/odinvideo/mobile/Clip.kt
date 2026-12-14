package com.odinvideo.mobile

import java.util.UUID

data class Clip(
    val id: String = UUID.randomUUID().toString(),
    val uri: String,
    val name: String,
    val sourceDurationMs: Long,
    val startMs: Long = 0,
    val endMs: Long = sourceDurationMs,
    val muted: Boolean = false,
    val volume: Float = 1f,
    val caption: String = "",
    val captionPosition: CaptionPosition = CaptionPosition.BOTTOM,
    val framing: Framing = Framing(),
    val isImage: Boolean = false,
    val audioFades: AudioFades = AudioFades(),
) {
    init {
        require(sourceDurationMs > 0)
        require(startMs >= 0 && endMs <= sourceDurationMs && endMs > startMs)
        require(volume.isFinite() && volume in 0f..1f)
    }
    val durationMs: Long get() = endMs - startMs

    fun split(offsetMs: Long): Pair<Clip, Clip>? {
        if (offsetMs < MIN_CLIP_MS || durationMs - offsetMs < MIN_CLIP_MS) return null
        val cut = startMs + offsetMs
        return copy(endMs = cut) to copy(id = UUID.randomUUID().toString(), startMs = cut)
    }

    fun withImageDuration(duration: Long): Clip {
        require(isImage && duration in MIN_CLIP_MS..MAX_IMAGE_MS)
        return copy(sourceDurationMs = duration, startMs = 0, endMs = duration)
    }

    companion object { const val MIN_CLIP_MS = 100L; const val MAX_IMAGE_MS = 300_000L }
}

enum class CaptionPosition { TOP, CENTER, BOTTOM }

data class MusicTrack(
    val uri: String,
    val name: String,
    val durationMs: Long,
    val volume: Float = 0.35f,
    val repeat: Boolean = true,
    val fades: AudioFades = AudioFades(),
) {
    init {
        require(durationMs >= Clip.MIN_CLIP_MS)
        require(volume.isFinite() && volume in 0f..1f)
    }
}

/** Output frame shape. Sizes use the short side, so "1080p" vertical is 1080x1920. */
enum class AspectFormat(val label: String, val ratioLabel: String, val widthUnits: Int, val heightUnits: Int) {
    VERTICAL("Vertical", "9:16", 9, 16),
    SQUARE("Quadrado", "1:1", 1, 1),
    HORIZONTAL("Horizontal", "16:9", 16, 9);

    val ratio: Float get() = widthUnits.toFloat() / heightUnits
    fun size(shortSide: Int): Pair<Int, Int> {
        val short = minOf(widthUnits, heightUnits)
        // Round to even pixels: H.264 encoders reject odd dimensions.
        fun even(units: Int) = (shortSide.toLong() * units / short).toInt() / 2 * 2
        return even(widthUnits) to even(heightUnits)
    }

    companion object {
        fun matching(width: Int, height: Int): AspectFormat = when {
            width <= 0 || height <= 0 -> HORIZONTAL
            height > width * 1.1f -> VERTICAL
            width > height * 1.1f -> HORIZONTAL
            else -> SQUARE
        }
    }
}

enum class FitMode { FIT, FILL }

/** offsetX/offsetY run from -1 to 1: the content moves within the free space left by zoom or bars. */
data class Framing(val mode: FitMode = FitMode.FIT, val zoom: Float = 1f, val offsetX: Float = 0f, val offsetY: Float = 0f) {
    init {
        require(zoom.isFinite() && zoom in MIN_ZOOM..MAX_ZOOM)
        require(offsetX.isFinite() && offsetX in -1f..1f && offsetY.isFinite() && offsetY in -1f..1f)
    }
    val isDefault: Boolean get() = this == Framing()

    /**
     * Scale and translation in normalized device coordinates (-1..1, y up) that place an
     * inWidth x inHeight frame inside an outWidth x outHeight frame. Returns [sx, sy, tx, ty].
     */
    fun transform(inWidth: Int, inHeight: Int, outWidth: Int, outHeight: Int): FloatArray {
        require(inWidth > 0 && inHeight > 0 && outWidth > 0 && outHeight > 0)
        val fitX = outWidth.toFloat() / inWidth
        val fitY = outHeight.toFloat() / inHeight
        val scale = (if (mode == FitMode.FILL) maxOf(fitX, fitY) else minOf(fitX, fitY)) * zoom
        val sx = inWidth * scale / outWidth
        val sy = inHeight * scale / outHeight
        // Positive offset reveals the right/bottom when cropped, and moves the image right/down when it has bars.
        return floatArrayOf(sx, sy, -offsetX * (sx - 1f), offsetY * (sy - 1f))
    }

    companion object { const val MIN_ZOOM = 1f; const val MAX_ZOOM = 3f }
}

data class Project(
    val clips: List<Clip> = emptyList(),
    val music: MusicTrack? = null,
    val format: AspectFormat = AspectFormat.HORIZONTAL,
    val transition: Transition = Transition(),
) {
    val durationMs: Long get() = clips.sumOf { it.durationMs }
    fun clipStartMs(id: String): Long {
        val index = clips.indexOfFirst { it.id == id }
        return if (index < 0) 0 else clips.take(index).sumOf { it.durationMs }
    }
    fun clipAt(positionMs: Long): Clip? {
        if (clips.isEmpty()) return null
        val position = positionMs.coerceIn(0, (durationMs - 1).coerceAtLeast(0))
        var end = 0L
        return clips.first { end += it.durationMs; position < end }
    }
}

fun timeLabel(ms: Long): String {
    val seconds = ms.coerceAtLeast(0) / 1000
    return "%02d:%02d.%01d".format(seconds / 60, seconds % 60, (ms.coerceAtLeast(0) % 1000) / 100)
}
