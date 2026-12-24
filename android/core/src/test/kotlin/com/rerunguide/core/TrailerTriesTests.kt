package com.rerunguide.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

class TrailerTriesTests {
    private val films = listOf("a", "b", "c").map { MediaItem(id = it, kind = MediaItem.Kind.movie, title = it, runtime = 90 * 60.0) }
    private val t0 = Instant.ofEpochSecond(1_800_000_000)

    /** Each candidate once, in order, then none: the station card. */
    @Test fun testEachCandidateOnce() {
        var t = TrailerTries()
        val order = mutableListOf<String>()
        while (true) { val m = t.next(films, t0) ?: break; order += m.id; t = t.adding(m, t0) }
        assertEquals(listOf("a", "b", "c"), order)
        assertEquals(listOf("a", "b", "c"), t.tried)
        assertNull(TrailerTries().next(emptyList(), t0))
    }

    /** The clock starts at the first try: a failure 19 s in still gets the next trailer, one 20 s in gets none. */
    @Test fun testBudget() {
        val t = TrailerTries().adding(films[0], t0)
        assertEquals(t0, t.since)
        assertEquals("b", t.next(films, t0.plusSeconds(19.0))?.id)
        val t2 = t.adding(films[1], t0.plusSeconds(19.0))
        assertEquals(t0, t2.since)   // later tries keep the first one's clock
        assertNull(t2.next(films, t0.plusSeconds(TrailerTries.budget)))
        assertEquals("c", t2.restarted().next(films, t0.plusSeconds(90.0))?.id)   // one that had played: a new clock, the same tries
        assertEquals(10.0, TrailerTries.startTimeout, 0.0)
        assertEquals(20.0, TrailerTries.budget, 0.0)
    }

    private fun films(n: Int) = (0 until n).map { MediaItem(id = "$it", kind = MediaItem.Kind.movie, title = "", runtime = 5400.0) }

    /** A trailer that ends gives way to the next film's; once each has played, the one that played longest ago is next. */
    @Test fun testPlaysOnThenRoundAgain() {
        var t = TrailerTries()
        val order = (0 until 7).map { i ->
            val now = t0.plusSeconds(i * 120.0)
            val m = t.next(films, now)!!
            t = t.adding(m, now).finished()
            m.id
        }
        assertEquals(listOf("a", "b", "c", "a", "b", "c", "a"), order)
    }

    /** However many films in a row have no trailer, the search goes on for 20 s; then a trailer that has played comes
     *  round, the longest ago first, until 40 s. One that played and dropped starts a new clock. */
    @Test fun testMisses() {
        val films = films(9)
        fun at(s: Double) = t0.plusSeconds(s)
        var t = TrailerTries().adding(films[0], t0)
        for (i in 1..3) t = t.adding(films[i], t0).finished()
        for (i in 4..7) { assertEquals("$i", t.next(films, at(19.0))?.id); t = t.adding(films[i], t0) }
        assertEquals("8", t.next(films, at(19.0))?.id)
        assertEquals("1", t.next(films, at(20.0))?.id)
        t = t.adding(films[1], at(20.0))
        assertEquals("2", t.next(films, at(39.0))?.id)
        assertNull(t.next(films, at(40.0)))
        assertEquals("8", t.restarted().next(films, at(90.0))?.id)
        assertEquals("8", t.finished().next(films, at(90.0))?.id)
    }

    private fun ids(own: List<MediaItem>, seed: Int, limit: Int = 16, safe: Boolean = false, library: () -> List<MediaItem>) =
        TrailerTries.candidates(own, safe, seed.toULong(), limit, library).map { it.id }

    /** The channel's own films first, then the library's, each once, both spread over their list; the library is not read
     *  for a first film the channel has. */
    @Test fun testCandidates() {
        val library = films(160)
        assertEquals(listOf("0", "40", "80", "120", "10"), ids(emptyList(), 0) { library }.take(5))
        assertEquals(listOf("0", "40", "80", "120", "10"), ids(library, 0) { emptyList() }.take(5))
        assertEquals(16, ids(emptyList(), 159) { library }.toSet().size)
        assertEquals(listOf("b", "c", "a"), ids(films, 1) { listOf(films[0]) + library }.take(3))
        assertEquals(16, ids(films + films, 1) { library }.size)
        assertEquals(listOf("b"), ids(films, 1, limit = 1) { error("read") })
        assertEquals(7, ids(emptyList(), 3) { library.take(7) }.size)
        assertEquals(emptyList<String>(), ids(emptyList(), 3) { emptyList() })
    }

    /** A channel with films of its own borrows only films with a rating it airs; one without takes any. */
    @Test fun testBorrowedRatings() {
        fun film(id: String, rating: String?) = MediaItem(id = id, kind = MediaItem.Kind.movie, title = "", contentRating = rating, runtime = 5400.0)
        val library = listOf(film("r", "R"), film("pg", "PG"), film("none", null), film("g", "G"), film("18", "de/18"))
        assertEquals(setOf("a", "b", "pg", "g"), ids(listOf(film("a", "PG"), film("b", "G")), 1) { library }.toSet())
        assertEquals(setOf("a"), ids(listOf(film("a", "PG-13")), 1) { library }.toSet())
        assertEquals(6, ids(listOf(film("a", "PG-13")), 1, safe = true) { library }.size)   // the library's films for kids: whatever their rating
        assertEquals(setOf("r", "pg", "none", "g", "18"), ids(emptyList(), 1) { library }.toSet())
    }

    /** PG-13 and below in the ways the servers write it. A film without a rating could be anything. */
    @Test fun testUpTo13() {
        for (r in listOf("G", "PG", "PG-13", "TV-Y", "TV-Y7-FV", "TV-G", "TV-PG", "tv-pg", "gb/U", "gb/PG", "gb/12A", "FSK-0", "DE-12", "nl/AL", "FR-TP", "fr/Tous publics", "it/T", "se/Btl", "br/L", "br/Livre", "dk/A", "ES-Ai", "FI-S", "IN-UA", "kr/All", "mx/B", "no/11 \u00E5r", "nz/R13", "Rated PG for mild language"))
            assertTrue(r, TrailerTries.upTo13(r))
        for (r in listOf(null, "", "R", "TV-14", "TV-MA", "NC-17", "X", "NR", "Not Rated", "Unrated", "18+", "gb/15", "FSK-16", "au/M", "TV-MA-L", "in/A", "ca/A", "MX-C", "MX-B-15", "UA-R", "Rated R for language (parts 1 & 2)", "Approved", "99999999999999999999"))
            assertFalse(r, TrailerTries.upTo13(r))
    }

    /** Ages 12 and up: no film with such a rating is one for kids, however the server writes it. */
    @Test fun testFrom12() {
        for (r in listOf("PG-13", "TV-14", "gb/12A", "gb/15", "FSK-16", "R", "ca/R", "Rated R", "Rated R for language (parts 1 & 2)", "TV-MA", "TV-MA-L", "au/M", "X", "NC-17"))
            assertTrue(r, TrailerTries.from12(r))
        for (r in listOf(null, "", "G", "PG", "TV-Y7", "TV-PG", "gb/U", "FSK-6", "PT-M/6", "se/7 \u00E5r", "ar/ATP", "Not Rated", "Approved"))
            assertFalse(r, TrailerTries.from12(r))
    }
}
