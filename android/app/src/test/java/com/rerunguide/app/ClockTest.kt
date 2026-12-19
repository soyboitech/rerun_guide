package com.rerunguide.app

import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId

/** What the guide says about a program up to 3 days ahead: its day, when that isn't today, and how long until it starts. */
class ClockTest {
    private fun at(day: Int, hour: Int, minute: Int = 0) = LocalDateTime.of(2026, 12, day, hour, minute).atZone(ZoneId.systemDefault()).toInstant()

    @Test fun dayOnlyWhenNotToday() {
        assertEquals("11:30", Clock.time(at(18, 23, 30), at(18, 20)))
        assertEquals("Sat 12:00", Clock.time(at(19, 0), at(18, 23, 50)))
        assertEquals("Mon 8:00", Clock.time(at(21, 20), at(18, 20)))
    }

    @Test fun startsIn() {
        val said = listOf(45, 125, 1439, 1440, 1441, 1500, 2730).map { Clock.startsIn(it * 60.0) }
        assertEquals(listOf("45 min", "2 hr 5 min", "23 hr 59 min", "1 day", "1 day", "1 day 1 hr", "1 day 21 hr").map { "Starts in $it" }, said)
        assertEquals("Starts in 2 days 1 hour", Clock.startsIn(49 * 3600.0, spoken = true))
    }
}
