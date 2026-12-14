@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)

package com.odinvideo.mobile

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import androidx.media3.common.C
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.OverlaySettings
import androidx.media3.common.audio.GainProcessor
import androidx.media3.common.util.Size
import androidx.media3.effect.BitmapOverlay
import androidx.media3.effect.GlMatrixTransformation
import androidx.media3.effect.OverlayEffect
import android.opengl.Matrix
import androidx.media3.effect.StaticOverlaySettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects

/** A new graph for each consumer: audio processors and overlays carry runtime state. */
fun Project.composition(shortSide: Int = 720, framingOverride: Pair<String, Framing>? = null): Composition {
    require(clips.isNotEmpty())
    val (width, height) = format.size(shortSide)
    val items = clips.map { clip ->
        val framing = framingOverride?.takeIf { it.first == clip.id }?.second ?: clip.framing
        // Every clip renders to the same frame size, so mixed orientations share one sequence.
        val videoEffects = mutableListOf<Effect>(FramingTransformation(framing, width, height))
        if (clip.caption.isNotBlank()) videoEffects += OverlayEffect(listOf(CaptionOverlay(clip.caption, clip.captionPosition)))
        EditedMediaItem.Builder(clip.mediaItem()).setDurationUs(clip.sourceDurationMs * 1000)
            .apply { if (clip.isImage) setFrameRate(30) }
            .setRemoveAudio(clip.muted || clip.isImage)
            .setEffects(Effects(listOf(gain(clip.volume, clip.audioFades, clip.durationMs)), videoEffects)).build()
    }
    val sequences = mutableListOf(EditedMediaItemSequence.withAudioAndVideoFrom(items))
    music?.let { track ->
        // Always bound music to the video: a long song must never extend the export.
        val total = if (track.repeat) durationMs else minOf(track.durationMs, durationMs)
        val musicItems = mutableListOf<EditedMediaItem>()
        var offset = 0L
        while (offset < total) {
            val length = minOf(track.durationMs, total - offset)
            val item = MediaItem.Builder().setUri(track.uri)
                .setClippingConfiguration(MediaItem.ClippingConfiguration.Builder().setEndPositionMs(length).build()).build()
            musicItems += EditedMediaItem.Builder(item).setDurationUs(track.durationMs * 1000)
                .setRemoveVideo(true).setEffects(Effects(listOf(gain(track.volume, track.fades, total, offset)), emptyList())).build()
            offset += length
        }
        sequences += EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_AUDIO)).addItems(musicItems).build()
    }
    return Composition.Builder(sequences).setEffects(Effects(emptyList(),
        if (transition.type == TransitionType.NONE) emptyList() else listOf(TransitionMatrix(transition, clips)))).build()
}

private class FramingTransformation(private val framing: Framing, private val width: Int, private val height: Int) : GlMatrixTransformation {
    private val matrix = FloatArray(16).also { Matrix.setIdentityM(it, 0) }
    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        val (sx, sy, tx, ty) = framing.transform(inputWidth, inputHeight, width, height)
        Matrix.setIdentityM(matrix, 0)
        Matrix.translateM(matrix, 0, tx, ty, 0f)
        Matrix.scaleM(matrix, 0, sx, sy, 1f)
        return Size(width, height)
    }
    override fun getGlMatrixArray(presentationTimeUs: Long): FloatArray = matrix
}

private fun gain(volume: Float, fades: AudioFades = AudioFades(), durationMs: Long = Long.MAX_VALUE, offsetMs: Long = 0) = GainProcessor(object : GainProcessor.GainProvider {
    override fun getGainFactorAtSamplePosition(samplePosition: Long, sampleRate: Int) =
        volume * fades.gain(offsetMs + samplePosition.toDouble() * 1000 / sampleRate, durationMs)
    override fun isUnityUntil(samplePosition: Long, sampleRate: Int) =
        if (volume == 1f && fades == AudioFades()) C.TIME_END_OF_SOURCE else C.TIME_UNSET
})

/** Size is relative to the processed frame, so preview and both export sizes agree. */
private class CaptionOverlay(private val text: String, position: CaptionPosition) : BitmapOverlay() {
    private var bitmap: Bitmap? = null
    private val settings = StaticOverlaySettings.Builder()
        .setBackgroundFrameAnchor(0f, when (position) {
            CaptionPosition.TOP -> 0.84f
            CaptionPosition.CENTER -> 0f
            CaptionPosition.BOTTOM -> -0.84f
        })
        .setOverlayFrameAnchor(0f, when (position) {
            CaptionPosition.TOP -> 1f
            CaptionPosition.CENTER -> 0f
            CaptionPosition.BOTTOM -> -1f
        }).build()

    override fun configure(videoSize: Size) {
        super.configure(videoSize)
        val padding = (minOf(videoSize.width, videoSize.height) * 0.018f).toInt().coerceAtLeast(4)
        val width = (videoSize.width * 0.86f).toInt().coerceAtLeast(padding * 2 + 1)
        val paint = TextPaint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            // Short side keeps text the same relative size in vertical, square and horizontal frames.
            textSize = minOf(videoSize.width, videoSize.height) * 0.065f
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        }
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, width - padding * 2)
            .setAlignment(Layout.Alignment.ALIGN_CENTER).setIncludePad(false)
            .setMaxLines(4).setEllipsize(android.text.TextUtils.TruncateAt.END).build()
        bitmap?.recycle()
        bitmap = Bitmap.createBitmap(width, layout.height + padding * 2, Bitmap.Config.ARGB_8888).also {
            val canvas = Canvas(it)
            canvas.drawRoundRect(0f, 0f, it.width.toFloat(), it.height.toFloat(), padding.toFloat(), padding.toFloat(),
                android.graphics.Paint().apply { color = 0xB0000000.toInt() })
            canvas.translate(padding.toFloat(), padding.toFloat())
            layout.draw(canvas)
        }
    }
    override fun getBitmap(presentationTimeUs: Long): Bitmap = checkNotNull(bitmap)
    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings = settings
    override fun release() { super.release(); bitmap?.recycle(); bitmap = null }
}


private class TransitionMatrix(private val transition: Transition, private val clips: List<Clip>) : androidx.media3.effect.RgbMatrix {
    private val matrix = FloatArray(16)
    override fun getMatrix(presentationTimeUs: Long, useHdr: Boolean): FloatArray {
        val visibility = transition.visibility(presentationTimeUs / 1000.0, clips)
        Matrix.setIdentityM(matrix, 0)
        matrix[0] = visibility; matrix[5] = visibility; matrix[10] = visibility
        val white = if (transition.type == TransitionType.WHITE) 1f - visibility else 0f
        matrix[12] = white; matrix[13] = white; matrix[14] = white
        return matrix
    }
}
