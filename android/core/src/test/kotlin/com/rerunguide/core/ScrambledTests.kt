package com.rerunguide.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ScrambledTests {
    /** Automatic numbering steps over 99, so the scrambled channel always has its number to itself. */
    @Test fun testNinetyNineIsReserved() {
        val numbers = ChannelBuilder.automaticChannels(from = DemoMediaServer.items).map { it.number }
        assertFalse(numbers.contains(Channel.scrambledNumber))
        assertEquals("numbers stay increasing around the gap", numbers.sorted(), numbers)
        assertEquals(numbers.size, numbers.toSet().size)
    }

    /** Hour-long slots with no trailer break, a few programs to rotate, and nothing the scheduler can't tile. */
    @Test fun testScrambledChannelShape() {
        val ch = Channel.scrambled
        assertEquals(99, ch.number)
        assertTrue(ch.isScrambled)
        assertFalse(ch.definition.trailerBreaks)
        assertTrue(ch.items.size >= 4)
        for (s in GuideGenerator.schedule(ch, day = instantOf(1_800_000_000.0))) {
            assertEquals("${s.item.title} should fill exactly one hour", 3600.0, s.duration, 0.0)
            assertEquals("no pad, so never a break on channel 99", s.item.runtime, s.duration, 0.0)
        }
    }

    /** No number twice, whatever the library did to the automatic ones: the viewer's numbers stay (`kept`), the rest step
     *  past them, past a custom channel's (50) and 99, and past each other. */
    @Test fun testNumberedOnce() {
        fun defs(vararg numbers: Pair<String, Int>) = numbers.map { (id, n) -> ChannelDefinition(id, n, id, "", emptyList()) }
        val out = ChannelBuilder.numberedOnce(defs("a" to 7, "b" to 8, "c" to 50, "d" to 51, "mine" to 7, "e" to 98, "f" to 98, "g" to 120),
            taken = setOf(50, 99), kept = setOf("mine"))
        assertEquals(listOf("a", "b", "c", "d", "mine", "e", "f", "g"), out.map { it.id })
        assertEquals(listOf(8, 9, 51, 52, 7, 98, 100, 120), out.map { it.number })
        // Two saved numbers that meet (from older lineups), and one that meets a custom channel's.
        assertEquals(listOf(12, 13, 51),
            ChannelBuilder.numberedOnce(defs("a" to 12, "b" to 12, "c" to 50), taken = setOf(50, 99), kept = setOf("a", "b", "c")).map { it.number })
        // A lineup that clashes with nothing is left alone.
        val auto = ChannelBuilder.automaticChannels(DemoMediaServer.items)
        assertEquals(auto, ChannelBuilder.numberedOnce(auto, taken = setOf(99), kept = emptySet()))
    }
}
