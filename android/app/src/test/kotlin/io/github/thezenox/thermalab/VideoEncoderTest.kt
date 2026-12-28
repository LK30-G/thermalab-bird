package io.github.thezenox.thermalab

import org.junit.Assert.*
import org.junit.Test

class VideoEncoderTest {
    @Test fun partialConstructionUnwindsEvenWhenReleaseFails() {
        val steps = listOf("codec", "file", "muxer", "bitmap", "surface", "stop")
        for (count in 1..steps.size) {
            val released = mutableListOf<String>()
            val rollback = EncoderRollback()
            for (step in steps.take(count)) rollback.defer {
                released.add(step)
                if (step == "muxer") error("release failed")
            }
            val failure = IllegalStateException("start failed")
            rollback.unwind(failure)
            assertEquals(steps.take(count).reversed(), released)
            assertEquals(if (count >= 3) 1 else 0, failure.suppressed.size)
        }
    }

    @Test fun exitWithoutEosIsNotSuccess() {
        val state = DrainState()
        state.requireWritable()
        state.threadExited = true
        assertFalse(state.complete)
        assertThrows(IllegalStateException::class.java) { state.requireWritable() }
    }

    @Test fun errorRejectsFramesBeforeExitAndOverridesEos() {
        val state = DrainState()
        state.drainError = IllegalStateException("write failed")
        assertThrows(IllegalStateException::class.java) { state.requireWritable() }
        state.sawEos = true
        state.threadExited = true
        assertFalse(state.complete)
    }

    @Test fun eosMustBeFollowedByExit() {
        val state = DrainState()
        state.sawEos = true
        assertFalse(state.complete)
        state.threadExited = true
        assertTrue(state.complete)
    }
}
