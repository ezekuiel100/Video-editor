package com.odinvideo.mobile

import org.junit.Assert.*
import org.junit.Test

class FadesTest {
    @Test fun audioEnvelopeHasLinearRampsAndUnityMiddle() {
        val fades = AudioFades(1000, 500)
        assertEquals(0f, fades.gain(0.0, 3000), 0.001f)
        assertEquals(0.5f, fades.gain(500.0, 3000), 0.001f)
        assertEquals(1f, fades.gain(1500.0, 3000), 0.001f)
        assertEquals(0.5f, fades.gain(2750.0, 3000), 0.001f)
        assertEquals(0f, fades.gain(3000.0, 3000), 0.001f)
    }
    @Test fun shortClipsClampBothRampsAndDisabledDoesNothing() {
        assertEquals(0.5f, AudioFades(5000, 5000).gain(25.0, 100), 0.001f)
        assertEquals(1f, AudioFades(5000, 5000).gain(50.0, 100), 0.001f)
        assertEquals(1f, AudioFades().gain(0.0, 100), 0.001f)
    }
    @Test fun transitionsUseEditedBoundariesWithoutChangingDuration() {
        val a = Clip(uri = "a", name = "a", sourceDurationMs = 8000, startMs = 5000)
        val b = Clip(uri = "b", name = "b", sourceDurationMs = 100, isImage = true)
        val transition = Transition(TransitionType.BLACK, 1000)
        assertEquals(1f, transition.visibility(2000.0, listOf(a,b)), 0.001f)
        assertEquals(0.5f, transition.visibility(2750.0, listOf(a,b)), 0.001f)
        assertEquals(0f, transition.visibility(3000.0, listOf(a,b)), 0.001f)
        assertEquals(0.5f, transition.visibility(3025.0, listOf(a,b)), 0.001f)
        assertEquals(3100L, Project(listOf(a,b), transition = transition).durationMs)
        assertEquals(1f, transition.visibility(3000.0, listOf(a)), 0.001f)
    }
    @Test fun splittingAndReorderingPreserveFades() {
        val clip = Clip(uri = "a", name = "a", sourceDurationMs = 4000, audioFades = AudioFades(500, 700))
        val (a,b) = requireNotNull(clip.split(2000))
        assertEquals(clip.audioFades, a.audioFades)
        assertEquals(clip.audioFades, b.audioFades)
    }
    @Test(expected = IllegalArgumentException::class) fun rejectsNegativeFade() { AudioFades(-1, 0) }
}
