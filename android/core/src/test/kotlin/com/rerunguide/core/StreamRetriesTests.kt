package com.rerunguide.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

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

    /** A stream that fails: before the picture a second try, then no subtitle, then the card; after it the tries first. */
    @Test fun testFailedStreams() {
        val r = StreamRetries()
        assertEquals(StreamRetries.Answer.second, r.failed(started = false, offline = false, late = false, tried = false, subtitle = true))
        assertEquals(StreamRetries.Answer.withoutSubtitle, r.failed(started = false, offline = false, late = false, tried = true, subtitle = true))
        assertEquals(StreamRetries.Answer.card, r.failed(started = false, offline = false, late = false, tried = true, subtitle = false))
        assertEquals(StreamRetries.Answer.withoutSubtitle, r.failed(started = false, offline = false, late = true, tried = false, subtitle = true))   // too late: no second try
        assertEquals(StreamRetries.Answer.card, r.failed(started = false, offline = true, late = false, tried = false, subtitle = true))   // no server: nothing else to blame
        assertEquals(0, r.used)

        assertEquals(StreamRetries.Answer.again, r.failed(started = true, offline = false, late = false, tried = false, subtitle = true))
        assertEquals(StreamRetries.Answer.again, r.failed(started = false, offline = false, late = true, tried = false, subtitle = true))   // the retry never started
        assertEquals(StreamRetries.Answer.card, r.failed(started = false, offline = true, late = false, tried = false, subtitle = true))
        assertEquals(StreamRetries.Answer.again, r.failed(started = true, offline = false, late = false, tried = false, subtitle = true))
        assertEquals(StreamRetries.Answer.card, r.failed(started = true, offline = false, late = false, tried = false, subtitle = true))
        assertEquals(StreamRetries.Answer.withoutSubtitle, r.failed(started = false, offline = false, late = false, tried = false, subtitle = true))   // its tries are spent
    }

    /** The card's own tries come ever later, and from the start again once the program has played well. */
    @Test fun testCardWaits() {
        val r = StreamRetries()
        assertEquals(listOf(30.0, 60.0, 120.0, 240.0, 300.0, 300.0), List(6) { r.cardWait() })
        repeat(StreamRetries.settled) { assertFalse(r.tick(waiting = false)) }
        assertEquals(30.0, r.cardWait(), 0.0)
    }

    /** A program started over stands while its picture doesn't run, and goes on from the same place. */
    @Test fun testProgramClock() {
        val t = Instant.EPOCH
        var c = ProgramClock(offset = 0.0, since = t, paused = false, runs = false, end = 5400.0)
        assertEquals(0.0, c.place(t.plusSeconds(25)), 0.0)                        // the stream takes 25 s to come
        c = c.turn(true, t.plusSeconds(25))
        assertEquals(75.0, c.place(t.plusSeconds(100)), 0.0)
        c = c.turn(false, t.plusSeconds(100))                                     // an outage of five minutes
        assertTrue(c.stands)
        assertEquals(75.0, c.place(t.plusSeconds(400)), 0.0)
        c = c.turn(true, t.plusSeconds(400))
        assertEquals(85.0, c.place(t.plusSeconds(410)), 0.0)

        // Paused while it waits: `since` stays, whatever the picture does.
        c = ProgramClock(offset = 75.0, since = t, paused = true, runs = false, end = 5400.0)
        assertEquals(c.copy(runs = true), c.turn(true, t.plusSeconds(10)))
        assertEquals(75.0, c.turn(true, t.plusSeconds(10)).place(t.plusSeconds(500)), 0.0)

        // Its last half minute isn't waited for.
        assertEquals(5369.0, ProgramClock(offset = 5369.0, since = t, paused = false, runs = false, end = 5400.0).place(t.plusSeconds(10)), 0.0)
        assertEquals(5380.0, ProgramClock(offset = 5370.0, since = t, paused = false, runs = false, end = 5400.0).place(t.plusSeconds(10)), 0.0)
    }
}
