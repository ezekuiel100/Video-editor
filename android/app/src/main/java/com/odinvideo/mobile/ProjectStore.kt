package com.odinvideo.mobile

import android.content.Context
import android.util.AtomicFile
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Stores edit decisions, never modifies source media. URI access is persisted by the picker. */
class ProjectStore(context: Context) {
    private val file = AtomicFile(File(context.filesDir, "project-v1.json"))

    fun load(): Project {
        if (!file.baseFile.exists()) return Project()
        val json = JSONObject(file.openRead().bufferedReader().use { it.readText() })
        require(json.getInt("version") in 1..5) { "Versão de projeto não suportada" }
        val items = json.getJSONArray("clips")
        val clips = List(items.length()) { index ->
            val item = items.getJSONObject(index)
            Clip(item.getString("id"), item.getString("uri"), item.getString("name"),
                item.getLong("duration"), item.getLong("start"), item.getLong("end"), item.getBoolean("muted"),
                item.optDouble("volume", 1.0).toFloat(), item.optString("caption", ""),
                CaptionPosition.entries.firstOrNull { it.name == item.optString("captionPosition") } ?: CaptionPosition.BOTTOM,
                item.optJSONObject("framing")?.let(::readFraming) ?: Framing(), item.optBoolean("isImage", false), readFades(item))
        }
        val music = json.optJSONObject("music")?.let {
            MusicTrack(it.getString("uri"), it.getString("name"), it.getLong("duration"),
                it.optDouble("volume", 0.35).toFloat(), it.optBoolean("repeat", true), readFades(it))
        }
        // Projects from v1/v2 were always rendered 16:9.
        val format = AspectFormat.entries.firstOrNull { it.name == json.optString("format") } ?: AspectFormat.HORIZONTAL
        return Project(clips, music, format, Transition(
            TransitionType.entries.firstOrNull { it.name == json.optString("transition") } ?: TransitionType.NONE,
            json.optLong("transitionMs", 600).coerceIn(200, 2000)))
    }

    private fun readFades(json: JSONObject) = AudioFades(json.optLong("fadeIn", 0).coerceIn(0, 5000), json.optLong("fadeOut", 0).coerceIn(0, 5000))

    private fun readFraming(json: JSONObject) = Framing(
        FitMode.entries.firstOrNull { it.name == json.optString("mode") } ?: FitMode.FIT,
        json.optDouble("zoom", 1.0).toFloat().coerceIn(Framing.MIN_ZOOM, Framing.MAX_ZOOM),
        json.optDouble("x", 0.0).toFloat().coerceIn(-1f, 1f),
        json.optDouble("y", 0.0).toFloat().coerceIn(-1f, 1f))

    fun save(project: Project) {
        val items = JSONArray()
        project.clips.forEach { clip ->
            items.put(JSONObject().put("id", clip.id).put("uri", clip.uri).put("name", clip.name)
                .put("isImage", clip.isImage).put("duration", clip.sourceDurationMs).put("start", clip.startMs)
                .put("end", clip.endMs).put("muted", clip.muted).put("volume", clip.volume)
                .put("fadeIn", clip.audioFades.inMs).put("fadeOut", clip.audioFades.outMs)
                .put("caption", clip.caption).put("captionPosition", clip.captionPosition.name)
                .put("framing", JSONObject().put("mode", clip.framing.mode.name).put("zoom", clip.framing.zoom)
                    .put("x", clip.framing.offsetX).put("y", clip.framing.offsetY)))
        }
        val json = JSONObject().put("version", 5).put("transition", project.transition.type.name).put("transitionMs", project.transition.durationMs).put("format", project.format.name).put("clips", items)
        project.music?.let {
            json.put("music", JSONObject().put("uri", it.uri).put("name", it.name)
                .put("duration", it.durationMs).put("volume", it.volume).put("repeat", it.repeat).put("fadeIn", it.fades.inMs).put("fadeOut", it.fades.outMs))
        }
        val stream = file.startWrite()
        try {
            stream.write(json.toString().toByteArray())
            file.finishWrite(stream)
        } catch (e: Exception) {
            file.failWrite(stream)
            throw e
        }
    }
}
