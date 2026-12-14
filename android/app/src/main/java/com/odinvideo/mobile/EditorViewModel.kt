package com.odinvideo.mobile

import android.app.Application
import android.content.Intent
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class EditorViewModel(application: Application) : AndroidViewModel(application) {
    private val store = ProjectStore(application)
    var clips by mutableStateOf<List<Clip>>(emptyList()); private set
    var music by mutableStateOf<MusicTrack?>(null); private set
    var format by mutableStateOf(AspectFormat.HORIZONTAL); private set
    var transition by mutableStateOf(Transition()); private set
    val project get() = Project(clips, music, format, transition)
    var selectedId by mutableStateOf<String?>(null); private set
    var message by mutableStateOf<String?>(null); private set
    var importing by mutableStateOf(false); private set
    var exporting by mutableStateOf(false); private set
    var exportProgress by mutableStateOf<Int?>(null); private set
    private var exportJob: Job? = null
    private val history = ArrayDeque<Project>()
    val selected get() = clips.firstOrNull { it.id == selectedId }
    val busy get() = importing || exporting
    val canUndo get() = history.isNotEmpty()

    init {
        runCatching { store.load() }.onSuccess { clips = it.clips; music = it.music; format = it.format; transition = it.transition; selectedId = it.clips.firstOrNull()?.id }
            .onFailure { message = "Não foi possível restaurar o projeto: ${it.localizedMessage}" }
    }

    fun select(id: String) { selectedId = id }
    fun dismissMessage() { message = null }
    private fun commit(next: List<Clip>, nextMusic: MusicTrack? = music, nextFormat: AspectFormat = format, nextTransition: Transition = transition) {
        if (busy) return
        runCatching { store.save(Project(next, nextMusic, nextFormat, nextTransition)) }.onSuccess {
            history.addLast(project)
            if (history.size > 30) history.removeFirst()
            clips = next
            music = nextMusic
            format = nextFormat
            transition = nextTransition
            if (next.none { it.id == selectedId }) selectedId = next.firstOrNull()?.id
        }.onFailure { message = "Não foi possível salvar a edição." }
    }

    fun undo() {
        if (busy || history.isEmpty()) return
        val previous = history.last()
        runCatching { store.save(previous) }.onSuccess {
            history.removeLast(); clips = previous.clips; music = previous.music; format = previous.format; transition = previous.transition
            selectedId = previous.clips.firstOrNull()?.id
        }.onFailure { message = "Não foi possível restaurar a edição." }
    }

    fun importVideos(uris: List<Uri>) {
        if (busy || uris.isEmpty()) return
        importing = true
        viewModelScope.launch {
            val failures = mutableListOf<String>()
            var firstShape: AspectFormat? = null
            val imported = withContext(Dispatchers.IO) {
                uris.mapNotNull { uri ->
                    runCatching {
                        val context = getApplication<Application>()
                        context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        val name = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                            if (it.moveToFirst()) it.getString(0) else null
                        } ?: "Vídeo"
                        MediaMetadataRetriever().use { metadata ->
                            metadata.setDataSource(context, uri)
                            require(metadata.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) == "yes")
                            val duration = metadata.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
                            require(duration >= Clip.MIN_CLIP_MS)
                            if (firstShape == null) firstShape = metadata.displayShape()
                            Clip(uri = uri.toString(), name = name, sourceDurationMs = duration)
                        }
                    }.onFailure { failures.add(uri.toString()) }.getOrNull()
                }
            }
            importing = false
            if (imported.isNotEmpty()) {
                // A new project adopts the first video's shape; later imports never change a chosen format.
                commit(clips + imported, nextFormat = if (clips.isEmpty()) firstShape ?: format else format)
                selectedId = imported.first().id
            }
            if (failures.isNotEmpty()) message = "${failures.size} arquivo(s) não puderam ser importados. Escolha vídeos disponíveis neste aparelho."
        }
    }

    fun importPhotos(uris: List<Uri>) {
        if (busy || uris.isEmpty()) return
        importing = true
        viewModelScope.launch {
            var firstShape: AspectFormat? = null
            val imported = withContext(Dispatchers.IO) {
                uris.mapNotNull { uri -> runCatching {
                    val resolver = getApplication<Application>().contentResolver
                    resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    val options = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    resolver.openInputStream(uri)?.use { android.graphics.BitmapFactory.decodeStream(it, null, options) }
                    require(options.outWidth > 0 && options.outHeight > 0)
                    val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                        if (it.moveToFirst()) it.getString(0) else null
                    } ?: "Foto"
                    if (firstShape == null) firstShape = AspectFormat.matching(options.outWidth, options.outHeight)
                    Clip(uri = uri.toString(), name = name, sourceDurationMs = 3000, isImage = true)
                }.getOrNull() }
            }
            importing = false
            if (imported.isNotEmpty()) {
                commit(clips + imported, nextFormat = if (clips.isEmpty()) firstShape ?: format else format)
                selectedId = imported.first().id
            }
            if (imported.size != uris.size) message = "Algumas fotos não puderam ser importadas. Use imagens disponíveis no aparelho."
        }
    }

    fun setPhotoDuration(duration: Long) {
        val clip = selected ?: return
        if (!clip.isImage || duration !in Clip.MIN_CLIP_MS..Clip.MAX_IMAGE_MS) return
        commit(clips.map { if (it.id == clip.id) it.withImageDuration(duration) else it })
    }

    fun trim(start: Long, end: Long) {
        val clip = selected ?: return
        if (start < 0 || end > clip.sourceDurationMs || end - start < Clip.MIN_CLIP_MS) return
        commit(clips.map { if (it.id == clip.id) it.copy(startMs = start, endMs = end) else it })
    }
    fun split(offset: Long) {
        val clip = selected ?: return
        val pair = clip.split(offset) ?: run { message = "Posicione o cursor a pelo menos 0,1 s das bordas."; return }
        commit(clips.flatMap { if (it.id == clip.id) listOf(pair.first, pair.second) else listOf(it) })
    }
    fun move(direction: Int) {
        val index = clips.indexOfFirst { it.id == selectedId }
        val target = index + direction
        if (index < 0 || target !in clips.indices) return
        val next = clips.toMutableList()
        val item = next.removeAt(index); next.add(target, item); commit(next)
    }
    fun reorder(ids: List<String>) {
        if (ids == clips.map { it.id }) return
        val next = reorderedClips(clips, ids) ?: return
        commit(next)
    }
    fun remove() = commit(clips.filterNot { it.id == selectedId })
    fun toggleMute() = commit(clips.map { if (it.id == selectedId) it.copy(muted = !it.muted) else it })

    fun setCaption(text: String, position: CaptionPosition) = commit(clips.map {
        if (it.id == selectedId) it.copy(caption = text.trim().take(120), captionPosition = position) else it
    })
    fun setVolume(volume: Float) = commit(clips.map {
        if (it.id == selectedId) it.copy(volume = volume.coerceIn(0f, 1f), muted = false) else it
    })
    fun setMusicSettings(volume: Float, repeat: Boolean) {
        val current = music ?: return
        commit(clips, current.copy(volume = volume.coerceIn(0f, 1f), repeat = repeat))
    }
    fun changeFormat(next: AspectFormat) { if (next != format) commit(clips, nextFormat = next) }
    fun setFraming(framing: Framing) = commit(clips.map { if (it.id == selectedId) it.copy(framing = framing) else it })
    fun setFramingForAll(framing: Framing) = commit(clips.map { it.copy(framing = framing) })
    fun changeTransition(value: Transition) = commit(clips, nextTransition = value)
    fun setClipFades(value: AudioFades) = commit(clips.map { if (it.id == selectedId) it.copy(audioFades = value) else it })
    fun setMusicFades(value: AudioFades) { music?.let { commit(clips, it.copy(fades = value)) } }
    fun removeMusic() = commit(clips, null)

    fun importMusic(uri: Uri) {
        if (busy) return
        importing = true
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val context = getApplication<Application>()
                    context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    val name = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                        if (it.moveToFirst()) it.getString(0) else null
                    } ?: "Música"
                    MediaMetadataRetriever().use {
                        it.setDataSource(context, uri)
                        require(it.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes")
                        MusicTrack(uri.toString(), name,
                            it.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0)
                    }
                }
            }
            importing = false
            result.onSuccess { commit(clips, it) }.onFailure { message = "Não foi possível importar esse áudio. Escolha um arquivo disponível no aparelho." }
        }
    }

    fun export(height: Int) {
        if (busy || clips.isEmpty()) return
        exporting = true
        exportJob = viewModelScope.launch {
            try {
                VideoExporter(getApplication()).export(project, height) { exportProgress = it }
                message = "Vídeo salvo na galeria, em Movies/EditorMobile."
            } catch (e: kotlinx.coroutines.CancellationException) {
                message = "Exportação cancelada."
                throw e
            } catch (e: Exception) {
                message = "Falha ao exportar: ${e.localizedMessage ?: "formato não suportado"}"
            } finally { exporting = false; exportProgress = null }
        }
    }
    fun cancelExport() { exportJob?.cancel() }
}

/** Shape as shown to the viewer, after the rotation stored by phone cameras. */
private fun MediaMetadataRetriever.displayShape(): AspectFormat? {
    val width = extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: return null
    val height = extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: return null
    val rotation = extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
    return if (rotation % 180 != 0) AspectFormat.matching(height, width) else AspectFormat.matching(width, height)
}
