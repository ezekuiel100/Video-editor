package com.odinvideo.mobile

data class AudioFades(val inMs: Long = 0, val outMs: Long = 0) {
    init { require(inMs in 0..5000 && outMs in 0..5000) }
    /** Each side is limited to half the edited duration so short clips remain well defined. */
    fun gain(timeMs: Double, durationMs: Long): Float {
        val input = minOf(inMs, durationMs / 2).toDouble()
        val output = minOf(outMs, durationMs / 2).toDouble()
        return minOf(if (input > 0) timeMs / input else 1.0,
            if (output > 0) (durationMs - timeMs) / output else 1.0).coerceIn(0.0, 1.0).toFloat()
    }
}

enum class TransitionType(val label: String) { NONE("Corte direto"), BLACK("Passagem pelo preto"), WHITE("Passagem pelo branco") }
data class Transition(val type: TransitionType = TransitionType.NONE, val durationMs: Long = 600) {
    init { require(durationMs in 200..2000) }
    fun visibility(timeMs: Double, clips: List<Clip>): Float {
        if (type == TransitionType.NONE) return 1f
        var boundary = 0L
        var result = 1.0
        clips.zipWithNext().forEach { (left, right) ->
            boundary += left.durationMs
            val before = minOf(durationMs / 2, left.durationMs / 2).coerceAtLeast(1)
            val after = minOf(durationMs / 2, right.durationMs / 2).coerceAtLeast(1)
            val distance = timeMs - boundary
            val value = if (distance < 0) -distance / before else distance / after
            result = minOf(result, value.coerceIn(0.0, 1.0))
        }
        return result.toFloat()
    }
}
