package com.odinvideo.mobile

import androidx.compose.runtime.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp

@Composable
fun PhotoDurationDialog(clip: Clip, dismiss: () -> Unit, apply: (Long) -> Unit) {
    var seconds by remember(clip.id) { mutableStateOf((clip.durationMs / 1000.0).toString()) }
    val duration = seconds.replace(',', '.').toDoubleOrNull()?.takeIf { it.isFinite() }?.times(1000)?.toLong()
    val valid = duration != null && duration in Clip.MIN_CLIP_MS..Clip.MAX_IMAGE_MS
    AlertDialog(onDismissRequest = dismiss, title = { Text("Duração da foto") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Defina por quantos segundos a foto aparece (0,1 a 300).")
            OutlinedTextField(value = seconds, onValueChange = { seconds = it }, label = { Text("Segundos") },
                singleLine = true, isError = !valid, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal))
        }
    }, confirmButton = { TextButton(enabled = valid, onClick = { apply(duration!!) }) { Text("Aplicar") } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancelar") } })
}
