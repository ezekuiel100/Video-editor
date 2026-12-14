package com.odinvideo.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp

@Composable
fun FadesDialog(title: String, fades: AudioFades, dismiss: () -> Unit, apply: (AudioFades) -> Unit) {
    var input by remember { mutableFloatStateOf(fades.inMs.toFloat()) }
    var output by remember { mutableFloatStateOf(fades.outMs.toFloat()) }
    AlertDialog(onDismissRequest = dismiss, title = { Text(title) }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Entrada: %.1f s".format(input / 1000))
            Slider(input, { input = it }, valueRange = 0f..5000f, steps = 49,
                modifier = Modifier.semantics { contentDescription = "Fade de entrada" })
            Text("Saída: %.1f s".format(output / 1000))
            Slider(output, { output = it }, valueRange = 0f..5000f, steps = 49,
                modifier = Modifier.semantics { contentDescription = "Fade de saída" })
            Text("Zero desativa. Cada fade ocupa no máximo metade do áudio. Na música repetida, os fades valem para o início e o fim da trilha completa.")
        }
    }, confirmButton = { TextButton(onClick = { apply(AudioFades(input.toLong(), output.toLong())) }) { Text("Aplicar") } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancelar") } })
}

@Composable
fun TransitionDialog(value: Transition, dismiss: () -> Unit, apply: (Transition) -> Unit) {
    var type by remember { mutableStateOf(value.type) }
    var duration by remember { mutableFloatStateOf(value.durationMs.toFloat()) }
    AlertDialog(onDismissRequest = dismiss, title = { Text("Transições") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            TransitionType.entries.forEach { option -> FilterChip(selected = type == option, onClick = { type = option }, label = { Text(option.label) }) }
            Text("Duração: %.1f s".format(duration / 1000))
            Slider(duration, { duration = it }, valueRange = 200f..2000f, steps = 17, enabled = type != TransitionType.NONE,
                modifier = Modifier.semantics { contentDescription = "Duração da transição" })
            Text("Aplica entre todos os clipes, sem mudar a duração do projeto. Em clipes curtos, a passagem é reduzida automaticamente.")
        }
    }, confirmButton = { TextButton(onClick = { apply(Transition(type, duration.toLong())) }) { Text("Aplicar") } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancelar") } })
}
