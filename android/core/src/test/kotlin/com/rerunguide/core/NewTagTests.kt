package com.rerunguide.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

    @Test fun testTagGoesInFrontOfTheLine() {
        assertEquals("NEW · 1982 · 106 min", item(1.0).withNewTag("1982 · 106 min", now))
        assertEquals("NEW", item(1.0).withNewTag("", now))
        assertEquals("1982 · 106 min", item(30.0).withNewTag("1982 · 106 min", now))
    }
}
