package com.odinvideo.mobile

import org.junit.Assert.*
import org.junit.Test

class ClipTest {
    @Test fun photoDurationAfterSplitResetsBoundsAndPreservesEdits() {
        val photo = Clip(uri = "content://test/photo", name = "Foto", sourceDurationMs = 3000,
            isImage = true, caption = "Teste", framing = Framing(zoom = 2f))
        val (_, right) = requireNotNull(photo.split(1000))
        val resized = right.withImageDuration(7500)
        assertTrue(resized.isImage)
        assertEquals(0L, resized.startMs)
        assertEquals(7500L, resized.durationMs)
        assertEquals(right.id, resized.id)
        assertEquals(photo.caption, resized.caption)
        assertEquals(photo.framing, resized.framing)
    }
    @Test(expected = IllegalArgumentException::class) fun rejectsZeroPhotoDuration() {
        Clip(uri = "photo", name = "Foto", sourceDurationMs = 3000, isImage = true).withImageDuration(0)
    }
    private val source = Clip(uri = "content://test/video", name = "Teste", sourceDurationMs = 10_000, startMs = 2_000, endMs = 8_000)

    @Test fun splitUsesTrimmedSourceOffsetsAndPreservesDuration() {
        val (left, right) = requireNotNull(source.split(1_500))
        assertEquals(2_000L, left.startMs)
        assertEquals(3_500L, left.endMs)
        assertEquals(left.endMs, right.startMs)
        assertEquals(8_000L, right.endMs)
        assertEquals(source.durationMs, left.durationMs + right.durationMs)
        assertEquals(source.id, left.id)
        assertNotEquals(left.id, right.id)
    }
    @Test fun rejectsCutsOutsideTrimmedRangeOrTooCloseToEdges() {
        listOf(-100L, 0L, 99L, 5_901L, 6_000L, 9_000L).forEach { assertNull(source.split(it)) }
        assertNotNull(source.split(100))
        assertNotNull(source.split(5_900))
    }
    @Test fun splittingMutedClipPreservesMuteOnBothParts() {
        val (left, right) = requireNotNull(source.copy(muted = true).split(3_000))
        assertTrue(left.muted && right.muted)
    }
    @Test(expected = IllegalArgumentException::class) fun rejectsInvertedTrim() {
        source.copy(startMs = 8_000, endMs = 2_000)
    }
}
