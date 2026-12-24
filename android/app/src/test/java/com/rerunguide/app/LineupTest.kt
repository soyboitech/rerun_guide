package com.rerunguide.app

import com.rerunguide.core.MediaItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId

/** What the open-the-app check found since the last full load is on every channel it fits, and counts for the lineup from
 *  the day after it was added, as after a full load. */
class LineupTest {
    @Test fun freshItems() {
        val day = LocalDate.now().atStartOfDay(ZoneId.systemDefault()).toInstant()
        fun film(id: String, director: String, days: Double) = MediaItem(id = id, kind = MediaItem.Kind.movie, title = id, genres = listOf("Drama"),
            runtime = 5400.0, directors = listOf(director), addedAt = day.plusSeconds((-days * 86_400).toLong()))
        val library = (1..4).map { film("a$it", "A", 100.0) } + (1..3).map { film("b$it", "B", 100.0) }
        for ((days, there) in listOf(0.0 to false, 0.5 to true)) {
            val r = AppModel.resolve(library, listOf(film("new", "B", days)), emptyMap(), emptyList())
            assertEquals(there, r.channels.any { it.id == "director:B" })
            assertTrue(r.channels.first { it.id == "genre:Drama:movies" }.items.any { it.id == "new" })
        }
    }
}
