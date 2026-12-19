@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class, androidx.media3.common.util.ExperimentalApi::class)
@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.odinvideo.mobile

import android.os.Bundle
import android.Manifest
import android.os.Build
import android.content.pm.PackageManager
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.transformer.CompositionPlayer
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.delay

private val Accent = Color(0xFFB7F36B)
private val Panel = Color(0xFF1B1D25)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT))
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(
                primary = Accent, onPrimary = Color(0xFF152006), background = Color(0xFF101116),
                surface = Panel, onSurface = Color(0xFFF3F3F6), secondary = Color(0xFFBFC5D3)
            )) { EditorScreen() }
        }
    }
}

@Composable
private fun EditorScreen(model: EditorViewModel = viewModel()) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    // The preview surface is sized for one frame shape; a fresh player avoids stale geometry after a format change.
    val player = remember(model.format) { CompositionPlayer.Builder(context).build() }
    var position by remember { mutableLongStateOf(0) }
    var playing by remember { mutableStateOf(false) }
    var playerError by remember { mutableStateOf<String?>(null) }
    var trimDialog by remember { mutableStateOf(false) }
    var exportDialog by remember { mutableStateOf(false) }
    var captionDialog by remember { mutableStateOf(false) }
    var volumeDialog by remember { mutableStateOf(false) }
    var transitionDialog by remember { mutableStateOf(false) }
    var clipFadesDialog by remember { mutableStateOf(false) }
    var musicFadesDialog by remember { mutableStateOf(false) }
    var musicDialog by remember { mutableStateOf(false) }
    // Non-null while the framing panel is open: previewed live, saved only on "Aplicar".
    var framingDraft by remember { mutableStateOf<Framing?>(null) }
    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { model.importPhotos(it) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { model.importVideos(it) }
    val musicPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { it?.let(model::importMusic) }
    var pendingHeight by rememberSaveable { mutableIntStateOf(0) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (pendingHeight != 0) model.export(pendingHeight)
        pendingHeight = 0
    }
    fun startExport(height: Int) {
        exportDialog = false
        if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED) {
            pendingHeight = height
            permission.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else model.export(height)
    }
    val snackbar = remember { SnackbarHostState() }
    val clips = model.clips
    val project = model.project
    val currentProject by rememberUpdatedState(project)
    val selected = model.selected
    val selectedPosition = (position - project.clipStartMs(selected?.id ?: "")).coerceIn(0, selected?.durationMs ?: 0)
    val previewOverride = framingDraft?.let { draft -> selected?.let { it.id to draft } }

    DisposableEffect(player, lifecycle) {
        val listener = object : Player.Listener {
            override fun onIsPlayingChanged(isPlaying: Boolean) { playing = isPlaying }
            override fun onPlayerError(error: PlaybackException) {
                android.util.Log.e("EditorPreview", "Falha na prévia", error)
                playerError = "Não foi possível reproduzir a prévia. Verifique os arquivos de origem ou reabra o editor."
            }
        }
        player.addListener(listener)
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) {
                player.pause()
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer); player.removeListener(listener); player.release() }
    }
    LaunchedEffect(model.selectedId) { framingDraft = null }
    LaunchedEffect(player, project, previewOverride) {
        player.pause()
        if (previewOverride != null) delay(120) // Coalesce slider drags and gestures into one rebuild.
        val start = project.clipStartMs(model.selectedId ?: "")
        val end = start + (project.clips.firstOrNull { it.id == model.selectedId }?.durationMs ?: 0)
        // While framing, stay on the frame being adjusted instead of jumping to the clip start.
        if (previewOverride == null || position !in start until end) position = start
        if (clips.isNotEmpty()) {
            player.setComposition(project.composition(framingOverride = previewOverride), position)
            player.prepare()
        } else player.stop()
        playerError = null
    }
    LaunchedEffect(player) {
        while (true) {
            position = player.currentPosition.coerceAtLeast(0)
            if (player.isPlaying) currentProject.clipAt(position)?.let { model.select(it.id) }
            delay(100)
        }
    }
    LaunchedEffect(ExportService.result) {
        ExportService.result?.let {
            snackbar.showSnackbar(it)
            ExportService.dismissResult()
        }
    }
    LaunchedEffect(model.message, playerError) {
        (model.message ?: playerError)?.let { snackbar.showSnackbar(it); model.dismissMessage(); playerError = null }
    }

    Scaffold(snackbarHost = { SnackbarHost(snackbar) }, containerColor = MaterialTheme.colorScheme.background) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.weight(1f)) {
                    Text("EDITOR", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Black)
                    Text("MOBILE  /  PROJETO LOCAL", style = MaterialTheme.typography.labelSmall, color = Accent)
                }
                IconButton(onClick = { player.pause(); model.undo() }, enabled = model.canUndo && !model.busy) {
                    Icon(Icons.Outlined.Undo, "Desfazer")
                }
                Button(onClick = { player.pause(); exportDialog = true }, enabled = clips.isNotEmpty() && !model.busy && framingDraft == null) {
                    Text("Exportar")
                }
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                AspectFormat.entries.forEach { value ->
                    FilterChip(selected = model.format == value, enabled = !model.busy && framingDraft == null,
                        onClick = { player.pause(); model.changeFormat(value) },
                        label = { Text("${value.label} ${value.ratioLabel}", style = MaterialTheme.typography.labelMedium) },
                        modifier = Modifier.semantics { contentDescription = "Formato ${value.label} ${value.ratioLabel}" })
                }
            }
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            // Height cap keeps vertical projects from pushing the tools off screen.
            Box(Modifier.heightIn(max = 420.dp).aspectRatio(model.format.ratio)
                .background(Color.Black, RoundedCornerShape(16.dp))
                .border(1.dp, if (framingDraft != null) Accent else Color(0xFF30333F), RoundedCornerShape(16.dp)),
                contentAlignment = Alignment.Center) {
                if (clips.isEmpty()) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(Icons.Outlined.Movie, null, tint = Accent, modifier = Modifier.size(40.dp))
                        Text("Sua próxima história começa aqui", style = MaterialTheme.typography.bodyMedium)
                        Text("Importe vídeos para começar", color = Color.Gray, style = MaterialTheme.typography.bodySmall)
                    }
                } else key(player) {
                    AndroidView(factory = { PlayerView(it).apply { this.player = player; useController = false } },
                        modifier = Modifier.fillMaxSize())
                }
                framingDraft?.let { draft ->
                    FramingGestures(draft) { framingDraft = it }
                }
            }
            }
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Text(timeLabel(position),
                    style = MaterialTheme.typography.labelLarge, modifier = Modifier.weight(1f))
                FilledTonalIconButton(enabled = clips.isNotEmpty() && !model.busy && framingDraft == null, onClick = {
                    if (playing) player.pause() else {
                        if (player.playbackState == Player.STATE_ENDED) player.seekTo(0)
                        player.play()
                    }
                }) { Icon(if (playing) Icons.Outlined.Pause else Icons.Outlined.PlayArrow, if (playing) "Pausar" else "Reproduzir") }
                Text(timeLabel(clips.sumOf { it.durationMs }), color = Color.Gray,
                    style = MaterialTheme.typography.labelLarge, modifier = Modifier.weight(1f).wrapContentWidth(Alignment.End))
            }
            if (selected != null) Slider(value = selectedPosition.toFloat(),
                modifier = Modifier.semantics { contentDescription = "Posição no clipe" },
                onValueChange = {
                    val target = project.clipStartMs(selected.id) + it.toLong()
                    player.seekTo(target); position = target
                },
                valueRange = 0f..selected.durationMs.toFloat(), enabled = !model.busy)

            EditorTimeline(clips, model.selectedId, position, enabled = !model.busy && framingDraft == null,
                onSelect = { clip ->
                    player.pause(); model.select(clip.id)
                    val target = project.clipStartMs(clip.id)
                    player.seekTo(target); position = target
                }, onDragStart = { player.pause() }, onReorder = model::reorder,
                onAddVideos = { picker.launch(arrayOf("video/*")) })
            OutlinedButton(onClick = { photoPicker.launch(arrayOf("image/*")) }, enabled = !model.busy) {
                Icon(Icons.Outlined.Add, null); Text("Fotos")
            }
            OutlinedButton(onClick = { player.pause(); transitionDialog = true }, enabled = !model.busy && clips.size > 1) {
                Text("Transições: ${model.transition.type.label}")
            }
            if (model.importing) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (selected != null && framingDraft != null) {
                FramingPanel(framingDraft!!, multipleClips = clips.size > 1, onChange = { framingDraft = it },
                    cancel = { framingDraft = null },
                    applyAll = { model.setFramingForAll(framingDraft!!); framingDraft = null }) {
                    model.setFraming(framingDraft!!); framingDraft = null
                }
            } else if (selected != null) {
                Text(selected.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall)
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Tool(if (selected.isImage) "Duração" else "Aparar", Icons.Outlined.Tune, !model.busy) { player.pause(); trimDialog = true }
                    Tool("Enquadrar", Icons.Outlined.Crop, !model.busy) { player.pause(); framingDraft = selected.framing }
                    Tool("Dividir", Icons.Outlined.ContentCut, !model.busy) {
                        player.pause(); model.split(player.currentPosition - project.clipStartMs(selected.id))
                    }
                    Tool(if (selected.muted) "Com som" else "Silenciar", Icons.Outlined.VolumeOff, !model.busy && !selected.isImage) { model.toggleMute() }
                    Tool("Texto", Icons.Outlined.Title, !model.busy) { player.pause(); captionDialog = true }
                    Tool("Fades", Icons.Outlined.Tune, !model.busy && !selected.isImage) { player.pause(); clipFadesDialog = true }
                    Tool("Volume", Icons.Outlined.VolumeUp, !model.busy && !selected.isImage) { player.pause(); volumeDialog = true }
                    Tool("Excluir", Icons.Outlined.DeleteOutline, !model.busy) { player.pause(); model.remove() }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = { player.pause(); model.move(-1) }, enabled = !model.busy && clips.firstOrNull()?.id != selected.id) {
                        Icon(Icons.Outlined.ArrowBack, null); Text("Antes")
                    }
                    OutlinedButton(onClick = { player.pause(); model.move(1) }, enabled = !model.busy && clips.lastOrNull()?.id != selected.id) {
                        Text("Depois"); Icon(Icons.Outlined.ArrowForward, null)
                    }
                }
            }
            HorizontalDivider(color = Color(0xFF30333F))
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("MÚSICA", style = MaterialTheme.typography.labelMedium)
                    Text(model.music?.name ?: "Adicione uma trilha sonora", maxLines = 1,
                        overflow = TextOverflow.Ellipsis, color = Color.Gray, style = MaterialTheme.typography.bodySmall)
                }
                if (model.music != null) IconButton(enabled = !model.busy, onClick = { player.pause(); musicDialog = true }) {
                    Icon(Icons.Outlined.Tune, "Ajustar música")
                }
                OutlinedButton(enabled = !model.busy && clips.isNotEmpty(), onClick = {
                    player.pause(); musicPicker.launch(arrayOf("audio/*"))
                }) { Text(if (model.music == null) "+ Música" else "Trocar") }
            }
            if (model.music != null) OutlinedButton(enabled = !model.busy, onClick = { player.pause(); musicFadesDialog = true }) { Text("Fades da música") }
            Text("Edições salvas automaticamente neste aparelho.", color = Color.Gray, style = MaterialTheme.typography.bodySmall)
        }
    }
    if (trimDialog && selected?.isImage == true) PhotoDurationDialog(selected, { trimDialog = false }) { duration ->
        model.setPhotoDuration(duration); trimDialog = false
    }
    if (trimDialog && selected != null && !selected.isImage) TrimDialog(selected, { trimDialog = false }) { start, end ->
        model.trim(start, end); trimDialog = false
    }
    if (captionDialog && selected != null) CaptionDialog(selected, { captionDialog = false }) { text, location ->
        model.setCaption(text, location); captionDialog = false
    }
    if (volumeDialog && selected != null) VolumeDialog(selected, { volumeDialog = false }) {
        model.setVolume(it); volumeDialog = false
    }
    if (musicDialog && model.music != null) MusicDialog(model.music!!, { musicDialog = false }, {
        model.removeMusic(); musicDialog = false
    }) { volume, repeat -> model.setMusicSettings(volume, repeat); musicDialog = false }
    if (transitionDialog) TransitionDialog(model.transition, { transitionDialog = false }) {
        model.changeTransition(it); transitionDialog = false
    }
    if (clipFadesDialog && selected != null) FadesDialog("Fades do clipe", selected.audioFades, { clipFadesDialog = false }) {
        model.setClipFades(it); clipFadesDialog = false
    }
    if (musicFadesDialog && model.music != null) FadesDialog("Fades da música", model.music!!.fades, { musicFadesDialog = false }) {
        model.setMusicFades(it); musicFadesDialog = false
    }
    if (exportDialog) AlertDialog(onDismissRequest = { exportDialog = false },
        title = { Text("Exportar vídeo") },
        text = { Text("MP4 ${model.format.label.lowercase()} (${model.format.ratioLabel}) com vídeo H.264: " +
            "${model.format.size(1080).let { "${it.first}×${it.second}" }} ou ${model.format.size(720).let { "${it.first}×${it.second}" }}. " +
            "O resultado será salvo na galeria. Você pode sair do editor. Ative as notificações para acompanhar o progresso.") },
        confirmButton = { TextButton(onClick = { startExport(1080) }) { Text("1080p") } },
        dismissButton = { TextButton(onClick = { startExport(720) }) { Text("720p") } })
    if (model.exporting) AlertDialog(onDismissRequest = {}, title = { Text("Exportando…") },
        text = { Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            model.exportProgress?.let { LinearProgressIndicator(progress = { it / 100f }, modifier = Modifier.fillMaxWidth()) }
                ?: LinearProgressIndicator(Modifier.fillMaxWidth())
            Text(model.exportProgress?.let { "$it%" } ?: "Preparando vídeo…")
            Text("Você pode usar outros apps enquanto o vídeo é salvo.")
        } }, confirmButton = { TextButton(onClick = { model.cancelExport() }) { Text("Cancelar") } })
}

@Composable
private fun CaptionDialog(clip: Clip, dismiss: () -> Unit, apply: (String, CaptionPosition) -> Unit) {
    var text by remember(clip.id) { mutableStateOf(clip.caption) }
    var location by remember(clip.id) { mutableStateOf(clip.captionPosition) }
    AlertDialog(onDismissRequest = dismiss, title = { Text("Texto do clipe") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            OutlinedTextField(value = text, onValueChange = { text = it.take(120) }, label = { Text("Seu texto") },
                minLines = 2, maxLines = 4, supportingText = { Text("${text.length}/120 • Durante todo este clipe") })
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf(CaptionPosition.TOP to "Topo", CaptionPosition.CENTER to "Centro", CaptionPosition.BOTTOM to "Rodapé").forEach { (value, label) ->
                    FilterChip(selected = location == value, onClick = { location = value }, label = { Text(label) })
                }
            }
            if (clip.caption.isNotEmpty()) TextButton(onClick = { apply("", location) }) { Text("Remover texto") }
        }
    }, confirmButton = { TextButton(onClick = { apply(text, location) }) { Text("Aplicar") } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancelar") } })
}

@Composable
private fun VolumeDialog(clip: Clip, dismiss: () -> Unit, apply: (Float) -> Unit) {
    var volume by remember(clip.id) { mutableFloatStateOf(if (clip.muted) 0f else clip.volume) }
    AlertDialog(onDismissRequest = dismiss, title = { Text("Volume do clipe") }, text = {
        Column {
            Text("${(volume * 100).toInt()}%")
            Slider(value = volume, onValueChange = { volume = it },
                modifier = Modifier.semantics { contentDescription = "Volume original" })
            Text("Ajusta o áudio original. A música tem volume separado.")
        }
    }, confirmButton = { TextButton(onClick = { apply(volume) }) { Text("Aplicar") } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancelar") } })
}

@Composable
private fun MusicDialog(music: MusicTrack, dismiss: () -> Unit, remove: () -> Unit, apply: (Float, Boolean) -> Unit) {
    var volume by remember(music) { mutableFloatStateOf(music.volume) }
    var repeat by remember(music) { mutableStateOf(music.repeat) }
    AlertDialog(onDismissRequest = dismiss, title = { Text("Trilha sonora") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(music.name, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text("Volume: ${(volume * 100).toInt()}%")
            Slider(value = volume, onValueChange = { volume = it },
                modifier = Modifier.semantics { contentDescription = "Volume da música" })
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Repetir até o fim", modifier = Modifier.weight(1f))
                Switch(checked = repeat, onCheckedChange = { repeat = it },
                    modifier = Modifier.semantics { contentDescription = "Repetir música até o fim" })
            }
            Text("A música começa junto com o projeto e termina, no máximo, no fim do vídeo.", style = MaterialTheme.typography.bodySmall)
            TextButton(onClick = remove) { Text("Remover música") }
        }
    }, confirmButton = { TextButton(onClick = { apply(volume, repeat) }) { Text("Aplicar") } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancelar") } })
}

@Composable
private fun FramingGestures(draft: Framing, onChange: (Framing) -> Unit) {
    val current by rememberUpdatedState(draft)
    Box(Modifier.fillMaxSize().semantics { contentDescription = "Arraste para posicionar, pinça para zoom" }
        .pointerInput(Unit) {
            detectTransformGestures { _, pan, zoom, _ ->
                val f = current
                // Cropped content follows the finger by revealing the opposite side; letterboxed content moves directly.
                val direction = if (f.mode == FitMode.FILL || f.zoom > 1f) -1f else 1f
                onChange(f.copy(
                    zoom = (f.zoom * zoom).coerceIn(Framing.MIN_ZOOM, Framing.MAX_ZOOM),
                    offsetX = (f.offsetX + direction * 2f * pan.x / size.width).coerceIn(-1f, 1f),
                    offsetY = (f.offsetY + direction * 2f * pan.y / size.height).coerceIn(-1f, 1f)))
            }
        })
}

@Composable
private fun FramingPanel(draft: Framing, multipleClips: Boolean, onChange: (Framing) -> Unit,
                         cancel: () -> Unit, applyAll: () -> Unit, apply: () -> Unit) {
    Column(Modifier.fillMaxWidth().background(Panel, RoundedCornerShape(16.dp)).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("ENQUADRAMENTO", style = MaterialTheme.typography.labelMedium, modifier = Modifier.weight(1f))
            TextButton(onClick = { onChange(Framing(mode = draft.mode)) }, enabled = draft != Framing(mode = draft.mode)) { Text("Centralizar") }
        }
        Text("Arraste a prévia para posicionar e use pinça para zoom.", color = Color.Gray, style = MaterialTheme.typography.bodySmall)
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            FilterChip(selected = draft.mode == FitMode.FIT, onClick = { onChange(draft.copy(mode = FitMode.FIT)) },
                label = { Text("Ajustar (inteiro)") })
            FilterChip(selected = draft.mode == FitMode.FILL, onClick = { onChange(draft.copy(mode = FitMode.FILL)) },
                label = { Text("Preencher (cortar)") })
        }
        Text("Zoom: %.1fx".format(draft.zoom), style = MaterialTheme.typography.bodySmall)
        Slider(value = draft.zoom, onValueChange = { onChange(draft.copy(zoom = it)) },
            valueRange = Framing.MIN_ZOOM..Framing.MAX_ZOOM, modifier = Modifier.semantics { contentDescription = "Zoom" })
        Text("Horizontal", style = MaterialTheme.typography.bodySmall)
        Slider(value = draft.offsetX, onValueChange = { onChange(draft.copy(offsetX = it)) },
            valueRange = -1f..1f, modifier = Modifier.semantics { contentDescription = "Posição horizontal" })
        Text("Vertical", style = MaterialTheme.typography.bodySmall)
        Slider(value = draft.offsetY, onValueChange = { onChange(draft.copy(offsetY = it)) },
            valueRange = -1f..1f, modifier = Modifier.semantics { contentDescription = "Posição vertical" })
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)) {
            if (multipleClips) TextButton(onClick = applyAll) { Text("Aplicar a todos") }
            TextButton(onClick = cancel) { Text("Cancelar") }
            Button(onClick = apply) { Text("Aplicar") }
        }
    }
}

@Composable
private fun Tool(label: String, icon: ImageVector, enabled: Boolean, onClick: () -> Unit) {
    FilledTonalButton(onClick = onClick, enabled = enabled, shape = RoundedCornerShape(12.dp),
        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 12.dp)) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Icon(icon, null, Modifier.size(22.dp)); Text(label, style = MaterialTheme.typography.labelSmall)
        }
    }
}

@Composable
private fun TrimDialog(clip: Clip, dismiss: () -> Unit, apply: (Long, Long) -> Unit) {
    var range by remember(clip.id) { mutableStateOf(clip.startMs.toFloat()..clip.endMs.toFloat()) }
    val valid = range.endInclusive.toLong() - range.start.toLong() >= Clip.MIN_CLIP_MS
    AlertDialog(onDismissRequest = dismiss, title = { Text("Aparar clipe") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Ajuste as duas bordas. O vídeo original é preservado.")
            RangeSlider(value = range, onValueChange = { range = it }, valueRange = 0f..clip.sourceDurationMs.toFloat())
            Text("${timeLabel(range.start.toLong())}  →  ${timeLabel(range.endInclusive.toLong())}")
        }
    }, confirmButton = { TextButton(enabled = valid, onClick = { apply(range.start.toLong(), range.endInclusive.toLong()) }) { Text("Aplicar") } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancelar") } })
}
