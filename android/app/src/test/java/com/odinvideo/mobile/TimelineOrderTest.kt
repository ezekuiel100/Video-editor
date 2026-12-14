package com.odinvideo.mobile

import org.junit.Assert.*
import org.junit.Test

class TimelineOrderTest {
    private val video = Clip(uri = "video", name = "Video", sourceDurationMs = 8000, startMs = 2000,
        caption = "Texto", volume = 0.5f, framing = Framing(zoom = 2f))
    private val photo = Clip(uri = "photo", name = "Foto", sourceDurationMs = 2500, isImage = true)
    @Test fun movingPreservesEditsAndChangesTimelineOffsets() {
        val result = requireNotNull(reorderedClips(listOf(video, photo), listOf(photo.id, video.id)))
        assertSame(photo, result[0])
        assertSame(video, result[1])
        assertEquals(2500L, Project(result).clipStartMs(video.id))
        assertEquals(8500L, Project(result).durationMs)
    }
    @Test fun staleMissingAndDuplicateIdsCannotRemoveMedia() {
        val clips = listOf(video, photo)
        assertNull(reorderedClips(clips, listOf(video.id)))
        assertNull(reorderedClips(clips, listOf(video.id, video.id)))
        assertNull(reorderedClips(clips, listOf(video.id, "deleted")))
    }
}
