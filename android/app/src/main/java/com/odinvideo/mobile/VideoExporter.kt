@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)

package com.odinvideo.mobile

import android.content.ContentValues
import android.content.Context
import android.provider.MediaStore
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.transformer.Composition
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.coroutines.coroutineContext

fun Clip.mediaItem(): MediaItem = MediaItem.Builder().setUri(uri).setMediaId(id)
    .apply { if (isImage) setImageDurationMs(sourceDurationMs) }
    .setClippingConfiguration(MediaItem.ClippingConfiguration.Builder()
        .setStartPositionMs(startMs).setEndPositionMs(endMs).build()).build()

class VideoExporter(private val context: Context) {
    /** Called on Main: Transformer and all its accessors must use the same looper. */
    suspend fun export(project: Project, height: Int, progress: (Int?) -> Unit) {
        require(height == 720 || height == 1080)
        val output = File.createTempFile("export-", ".mp4", context.cacheDir)
        output.delete() // Transformer creates its output.
        var completed = false
        var failure: ExportException? = null
        val composition = project.composition(height)
        val transformer = Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H264).setAudioMimeType(MimeTypes.AUDIO_AAC)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) { completed = true }
                override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) {
                    failure = exportException
                }
            }).build()
        try {
            transformer.start(composition, output.absolutePath)
            val holder = ProgressHolder()
            while (!completed) {
                failure?.let { throw it }
                progress(if (transformer.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) holder.progress else null)
                delay(200)
            }
            withContext(Dispatchers.IO) { publish(output) }
        } finally {
            transformer.cancel()
            output.delete()
        }
    }

    private suspend fun publish(file: File) {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, "Editor_${System.currentTimeMillis()}.mp4")
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(MediaStore.Video.Media.RELATIVE_PATH, "Movies/EditorMobile")
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
            ?: error("Não foi possível criar o vídeo na galeria")
        try {
            resolver.openOutputStream(uri)?.use { destination ->
                file.inputStream().use { source ->
                    val buffer = ByteArray(1024 * 256)
                    while (true) {
                        coroutineContext.ensureActive()
                        val count = source.read(buffer)
                        if (count == -1) break
                        destination.write(buffer, 0, count)
                    }
                }
            } ?: error("Não foi possível gravar o vídeo")
            coroutineContext.ensureActive()
            resolver.update(uri, ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
    }
}
