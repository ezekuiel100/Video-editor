package com.odinvideo.mobile

/** Reject stale or incomplete drag results rather than dropping media. */
fun reorderedClips(clips: List<Clip>, ids: List<String>): List<Clip>? {
    if (ids.size != clips.size || ids.toSet() != clips.map { it.id }.toSet()) return null
    val byId = clips.associateBy { it.id }
    return ids.map { byId.getValue(it) }
}
