package com.rerunguide.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The guide's NEW tag: added in the last 14 days and not watched yet. */
class NewTagTests {
    private val now = instantOf(2_000_000_000.0)
    private fun item(daysAgo: Double?, watched: Boolean = false) =
        MediaItem(id = "1", kind = MediaItem.Kind.movie, title = "Night Shift", year = 1982, runtime = 6360.0,
                  addedAt = daysAgo?.let { now.plusSeconds(-it * 86_400) }, watched = watched)

    @Test fun testNewIsRecentAndUnwatched() {
        assertTrue(item(0.0).isNew(now))
        assertTrue(item(13.9).isNew(now))
        assertFalse(item(14.1).isNew(now))
        assertFalse(item(1.0, watched = true).isNew(now))
        assertFalse(item(null).isNew(now))   // the server never said when
    }

    /** Stars in half steps, floor(rating + 0.5) in every port; the cast line names the first three. */
    @Test fun testStarsAndCast() {
        fun film(r: Double?, actors: List<String> = emptyList()) =
            MediaItem(id = "f", kind = MediaItem.Kind.movie, title = "F", year = 1999, runtime = 5820.0, actors = actors, rating = r)
        assertEquals(listOf(9, 7, null, 10, 10, 10, 10, null, 10),
            listOf(8.5, 6.5, 0.4, 9.75, 10.0, 11.0, Double.POSITIVE_INFINITY, Double.NaN, 1e19).map { film(it).halfStars })
        assertNull(film(null).halfStars)
        assertEquals(listOf("★★★½", "★★"), listOf(6.5, 4.0).map { film(it).stars })
        assertEquals(listOf("3 and a half stars", "1 star", "Half a star", "1 and a half stars", "2 stars"),
            listOf(6.5, 2.0, 1.0, 3.0, 4.0).map { film(it).spokenStars })
        assertEquals("1999 · 97 min · ★★★★½", film(8.5).ratedInfoLine)
        assertEquals("1999 · 97 min, 4 and a half stars", film(8.5).spokenInfoLine)
        assertEquals("1999 · 97 min", film(null).ratedInfoLine)
        assertEquals("With A, B, C", film(null, listOf("A", "B", "C", "D")).castLine)
        assertEquals("With A", film(null, listOf("A")).castLine)
        assertNull(film(null).castLine)
    }

    @Test fun testTagGoesInFrontOfTheLine() {
        assertEquals("NEW · 1982 · 106 min", item(1.0).withNewTag("1982 · 106 min", now))
        assertEquals("NEW", item(1.0).withNewTag("", now))
        assertEquals("1982 · 106 min", item(30.0).withNewTag("1982 · 106 min", now))
    }
}
