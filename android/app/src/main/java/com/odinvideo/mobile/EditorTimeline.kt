package com.odinvideo.mobile

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.util.LruCache
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.*
import kotlin.math.abs

private val thumbnails = object : LruCache<String, Bitmap>(12 * 1024 * 1024) {
    override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
}

@Composable
private fun ClipThumbnail(clip: Clip, modifier: Modifier) {
    val context = LocalContext.current
    val key = "${clip.uri}:${clip.startMs}:${clip.endMs}:${clip.isImage}"
    val bitmap by produceState<Bitmap?>(null, key) {
        value = withContext(Dispatchers.IO) {
            thumbnails.get(key) ?: runCatching {
                if (clip.isImage) ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, Uri.parse(clip.uri))) { decoder, info, _ ->
                    val scale = 320f / maxOf(info.size.width, info.size.height)
                    decoder.setTargetSize((info.size.width * scale).toInt().coerceAtLeast(1), (info.size.height * scale).toInt().coerceAtLeast(1))
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                } else MediaMetadataRetriever().use {
                    it.setDataSource(context, Uri.parse(clip.uri))
                    it.getScaledFrameAtTime((clip.startMs + minOf(clip.durationMs / 2, 500)) * 1000,
                        MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 320, 180)
                }
            }.getOrNull()?.also { thumbnails.put(key, it) }
        }
    }
    Box(modifier.background(Color(0xFF30333F))) {
        bitmap?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
            ?: Text(if (clip.isImage) "FOTO" else "VÍDEO", Modifier.align(Alignment.Center), style = MaterialTheme.typography.labelSmall)
    }
}

@Composable
fun EditorTimeline(clips: List<Clip>, selectedId: String?, positionMs: Long, enabled: Boolean,
                   onSelect: (Clip) -> Unit, onDragStart: () -> Unit, onReorder: (List<String>) -> Unit,
                   onAddVideos: () -> Unit) {
    var zoom by rememberSaveable { mutableFloatStateOf(40f) }
    val state = rememberLazyListState()
    var draft by remember(clips) { mutableStateOf(clips) }
    var dragged by remember { mutableStateOf<String?>(null) }
    var dragX by remember { mutableFloatStateOf(0f) }
    var grabX by remember { mutableFloatStateOf(0f) }
    val density = LocalDensity.current
    val edge = with(density) { 40.dp.toPx() }
    val currentDraft by rememberUpdatedState(draft)
    val currentReorder by rememberUpdatedState(onReorder)
    val startDrag by rememberUpdatedState(onDragStart)
    fun moveAtPointer() {
        val id = dragged ?: return
        val from = draft.indexOfFirst { it.id == id }
        val target = state.layoutInfo.visibleItemsInfo.firstOrNull {
            it.key != id && dragX >= it.offset && dragX < it.offset + it.size
        } ?: return
        val to = draft.indexOfFirst { it.id == target.key }
        // Swap only after crossing the neighbor's midpoint, avoiding boundary oscillation.
        if (from >= 0 && to >= 0 && ((to > from && dragX > target.offset + target.size / 2) ||
                    (to < from && dragX < target.offset + target.size / 2))) {
            state.requestScrollToItem(state.firstVisibleItemIndex, state.firstVisibleItemScrollOffset)
            draft = draft.toMutableList().apply { add(to, removeAt(from)) }
        }
    }
    LaunchedEffect(dragged, enabled) {
        if (!enabled) { dragged = null; draft = clips }
        while (dragged != null && enabled) {
            val end = state.layoutInfo.viewportEndOffset
            val delta = when { dragX < edge -> -12f; dragX > end - edge -> 12f; else -> 0f }
            if (delta != 0f) { state.scrollBy(delta); moveAtPointer() }
            delay(16)
        }
    }
    LaunchedEffect(selectedId) {
        if (dragged == null) {
            val index = clips.indexOfFirst { it.id == selectedId }
            if (index >= 0 && state.layoutInfo.visibleItemsInfo.none { it.index == index }) state.animateScrollToItem(index)
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("TIMELINE", Modifier.weight(1f), style = MaterialTheme.typography.labelMedium)
            Text("${clips.size} clipe(s)", style = MaterialTheme.typography.labelSmall)
            TextButton(onClick = onAddVideos, enabled = enabled) { Text("+ Vídeos") }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Zoom", style = MaterialTheme.typography.labelSmall)
            Slider(value = zoom, onValueChange = { zoom = it }, valueRange = 16f..100f,
                enabled = enabled && dragged == null, modifier = Modifier.weight(1f).semantics { contentDescription = "Zoom da timeline" })
            Text("%.1fx".format(zoom / 40), style = MaterialTheme.typography.labelSmall)
        }
        Text("Segure e arraste para reordenar. Deslize para navegar.", color = Color.Gray, style = MaterialTheme.typography.bodySmall)
        LazyRow(state = state, userScrollEnabled = dragged == null,
            horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth().height(120.dp)
                .semantics { contentDescription = "Timeline de clipes" }
                .pointerInput(enabled) {
                    if (enabled) detectDragGesturesAfterLongPress(
                        onDragStart = { point ->
                            val item = state.layoutInfo.visibleItemsInfo.firstOrNull { point.x >= it.offset && point.x < it.offset + it.size }
                            if (item != null) { dragged = item.key as String; dragX = point.x; grabX = point.x - item.offset; startDrag() }
                        },
                        onDrag = { change, amount -> if (dragged != null) { change.consume(); dragX += amount.x; moveAtPointer() } },
                        onDragEnd = { if (dragged != null) currentReorder(currentDraft.map { it.id }); dragged = null },
                        onDragCancel = { dragged = null; draft = clips })
                }) {
            items(draft, key = { it.id }) { clip ->
                val active = clip.id == selectedId
                val width = (clip.durationMs / 1000f * zoom).coerceIn(80f, 1200f)
                val start = clips.takeWhile { it.id != clip.id }.sumOf { it.durationMs }
                val playhead = (positionMs - start).toFloat() / clip.durationMs
                Column(Modifier.width(width.dp).fillMaxHeight().zIndex(if (dragged == clip.id) 1f else 0f)
                    .graphicsLayer {
                        translationX = if (dragged == clip.id) dragX - grabX - (state.layoutInfo.visibleItemsInfo.firstOrNull { it.key == clip.id }?.offset ?: 0) else 0f
                        alpha = if (dragged == clip.id) 0.85f else 1f
                    }
                    .background(Color(0xFF1B1D25), RoundedCornerShape(8.dp))
                    .border(2.dp, if (active || dragged == clip.id) MaterialTheme.colorScheme.primary else Color(0xFF30333F), RoundedCornerShape(8.dp))
                    .clickable(enabled = enabled && dragged == null) { onSelect(clip) }
                    .semantics { contentDescription = "Clipe ${clip.name}, ${timeLabel(clip.durationMs)}" }
                    .padding(4.dp)) {
                    Text(timeLabel(start), style = MaterialTheme.typography.labelSmall)
                    Box(Modifier.fillMaxWidth().weight(1f)) {
                        ClipThumbnail(clip, Modifier.fillMaxSize())
                        if (playhead >= 0f && playhead < 1f) Box(Modifier.offset(x = ((width - 8) * playhead).dp)
                            .width(2.dp).fillMaxHeight().background(MaterialTheme.colorScheme.primary))
                    }
                    Text(clip.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelSmall)
                    Text(timeLabel(clip.durationMs), style = MaterialTheme.typography.labelSmall)
                }
            }
        }
    }
}
