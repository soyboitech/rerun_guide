package com.rerunguide.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StreamRetriesTests {
    /** A stand counts in a row, an end only well before the program's, three tries in all until it has played well. */
    @Test fun testLostStreams() {
        val r = StreamRetries()
        repeat(StreamRetries.stall - 1) { assertFalse(r.tick(waiting = true)) }
        assertFalse(r.tick(waiting = false))   // it plays again: the next stand counts from nothing
        repeat(StreamRetries.stall - 1) { assertFalse(r.tick(waiting = true)) }
        assertTrue(r.tick(waiting = true))
        assertEquals(1, r.used)

        assertFalse(r.tick(waiting = false, ended = 30.0))   // over, give or take
        assertTrue(r.tick(waiting = false, ended = 31.0))
        assertTrue(r.take())
        assertFalse(r.take())
        repeat(1000) { assertFalse(r.tick(waiting = false, ended = 600.0)); assertFalse(r.tick(waiting = true)) }   // a short file: no loop

        repeat(StreamRetries.settled - 1) { assertFalse(r.tick(waiting = false)) }
        assertEquals(3, r.used)
        assertFalse(r.tick(waiting = false))
        assertEquals(0, r.used)
        assertTrue(r.take())
    }
}
