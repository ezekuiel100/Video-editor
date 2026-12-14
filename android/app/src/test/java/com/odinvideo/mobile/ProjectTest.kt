package com.odinvideo.mobile

import org.junit.Assert.*
import org.junit.Test

class ProjectTest {
    private val first = Clip(uri = "content://first", name = "A", sourceDurationMs = 10_000,
        startMs = 2_000, endMs = 5_000, volume = 0.4f, caption = "Olá", captionPosition = CaptionPosition.TOP)
    private val second = Clip(uri = "content://second", name = "B", sourceDurationMs = 4_000)
    private val project = Project(listOf(first, second))

    @Test fun playheadUsesEditedDurationsAndAdvancesAtBoundary() {
        assertEquals(7_000L, project.durationMs)
        assertEquals(3_000L, project.clipStartMs(second.id))
        assertEquals(first.id, project.clipAt(2_999)?.id)
        assertEquals(second.id, project.clipAt(3_000)?.id)
        assertEquals(second.id, project.clipAt(7_000)?.id)
        assertEquals(first.id, project.clipAt(-1)?.id)
        assertNull(Project().clipAt(0))
    }
    @Test fun reorderedClipsUseNewOffsets() {
        val reordered = project.copy(clips = listOf(second, first))
        assertEquals(4_000L, reordered.clipStartMs(first.id))
        assertEquals(first.id, reordered.clipAt(4_000)?.id)
    }
    @Test fun splittingPreservesTextPositionAndVolume() {
        val (left, right) = requireNotNull(first.split(1_000))
        listOf(left, right).forEach {
            assertEquals("Olá", it.caption)
            assertEquals(CaptionPosition.TOP, it.captionPosition)
            assertEquals(0.4f, it.volume, 0.001f)
        }
    }
    @Test fun musicDoesNotChangeProjectDuration() {
        val withMusic = project.copy(music = MusicTrack("content://music", "Música", 90_000))
        assertEquals(project.durationMs, withMusic.durationMs)
    }
    @Test fun formatSizesUseShortSideAndEvenPixels() {
        assertEquals(1080 to 1920, AspectFormat.VERTICAL.size(1080))
        assertEquals(720 to 720, AspectFormat.SQUARE.size(720))
        assertEquals(1920 to 1080, AspectFormat.HORIZONTAL.size(1080))
        assertEquals(1280 to 720, AspectFormat.HORIZONTAL.size(720))
    }
    @Test fun detectsShapeOfSourceVideo() {
        assertEquals(AspectFormat.VERTICAL, AspectFormat.matching(1080, 1920))
        assertEquals(AspectFormat.SQUARE, AspectFormat.matching(1000, 1050))
        assertEquals(AspectFormat.HORIZONTAL, AspectFormat.matching(1920, 1080))
    }
    @Test fun fitLetterboxesAndFillCropsHorizontalVideoInVerticalFrame() {
        val fit = Framing().transform(1920, 1080, 1080, 1920)
        assertEquals(1f, fit[0], 0.001f)            // full width
        assertEquals(0.3164f, fit[1], 0.001f)       // bars above and below
        val fill = Framing(FitMode.FILL).transform(1920, 1080, 1080, 1920)
        assertEquals(3.1605f, fill[0], 0.001f)      // sides cropped
        assertEquals(1f, fill[1], 0.001f)
    }
    @Test fun offsetsNeverExposeEmptyAreaWhenCropping() {
        val (sx, _, tx, _) = Framing(FitMode.FILL, offsetX = 1f).transform(1920, 1080, 1080, 1920)
        assertEquals(1f, tx + sx, 0.001f)           // right edge of video meets right edge of frame
        val left = Framing(FitMode.FILL, offsetX = -1f).transform(1920, 1080, 1080, 1920)
        assertEquals(-1f, left[2] - left[0], 0.001f)
        val barred = Framing(offsetY = 1f).transform(1920, 1080, 1080, 1920)
        assertEquals(-1f, barred[3] - barred[1], 0.001f) // letterboxed video moves to the bottom edge
    }
    @Test fun splittingPreservesFraming() {
        val framed = first.copy(framing = Framing(FitMode.FILL, 1.5f, 0.2f, -0.3f))
        val (left, right) = requireNotNull(framed.split(1_000))
        assertEquals(framed.framing, left.framing)
        assertEquals(framed.framing, right.framing)
    }
    @Test(expected = IllegalArgumentException::class) fun rejectsZoomBelowFit() { Framing(zoom = 0.5f) }
    @Test(expected = IllegalArgumentException::class) fun rejectsInvalidClipVolume() { first.copy(volume = Float.NaN) }
    @Test(expected = IllegalArgumentException::class) fun rejectsMusicGainAboveUnity() { MusicTrack("content://music", "Música", 1_000, volume = 1.1f) }
}
