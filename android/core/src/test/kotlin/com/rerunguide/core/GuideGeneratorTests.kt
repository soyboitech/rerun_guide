package com.rerunguide.core

import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.floor
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime

class GuideGeneratorTests {
    private val cal: ZoneId = ZoneId.of("America/Los_Angeles")
    private val block = GuideGenerator.blockLength
    private val demo = DemoMediaServer.items

    private fun date(y: Int, m: Int, d: Int, h: Int = 0, min: Int = 0): Instant = ZonedDateTime.of(y, m, d, h, min, 0, 0, cal).toInstant()
    private fun channel(id: String, vararg minutes: Int) = Channel(id = id, number = 2, name = id, items = minutes.mapIndexed { i, m ->
        MediaItem(id = "$id-$i", kind = MediaItem.Kind.movie, title = "${m}m", runtime = (m * 60).toDouble())
    })
    private val lineup: List<Channel> get() = ChannelBuilder.channels(from = demo)
    private val comedy: Channel get() = lineup.first { it.id == "genre:Comedy:tv" }

    private fun assertTiles(slots: List<Slot>, day: Instant) {
        val start = day.atZone(cal).toLocalDate().atStartOfDay(cal)
        val end = start.toLocalDate().plusDays(1).atStartOfDay(cal).toInstant()
        assertEquals(start.toInstant(), slots.first().start)
        assertEquals(end, slots.last().end)
        for ((a, b) in slots.zipWithNext()) assertEquals(a.end, b.start)
        // On the half-hour grid, except short programs sharing a half hour: those stay inside it.
        fun offset(t: Instant) = t.secondsSince(start.toInstant())
        for (s in slots.dropLast(1)) {
            assertTrue(s.duration > 0)
            val half = floor(offset(s.start) / block)
            if (offset(s.start) % block != 0.0 || offset(s.end) % block != 0.0) {
                assertTrue("${s.item.title} crosses a half hour", offset(s.end) <= (half + 1) * block)
            }
        }
        assertTrue(slots.last().duration > 0)
    }

    // MARK: Scheduler

    @Test fun testDeterministicPerChannelDay() {
        assertTrue(comedy.items.size >= 8)
        val a = GuideGenerator.schedule(comedy, day = date(2026, 1, 5), calendar = cal)
        val b = GuideGenerator.schedule(comedy, day = date(2026, 1, 5, 13, 37), calendar = cal)
        assertEquals(a, b)
        // A shuffle channel of films draws a new day (the two-show Comedy TV tape is three whole rounds a day).
        val films = lineup.first { it.id == "genre:Comedy:movies" }
        assertNotEquals(GuideGenerator.schedule(films, day = date(2026, 1, 5), calendar = cal).map { it.item.id },
                        GuideGenerator.schedule(films, day = date(2026, 1, 6), calendar = cal).map { it.item.id })
    }

    @Test fun testDayTiling() {
        for (ch in lineup) {
            for (d in 0 until 5) assertTiles(GuideGenerator.schedule(ch, day = date(2026, 1, 1 + d), calendar = cal), date(2026, 1, 1 + d))
        }
        val single = GuideGenerator.schedule(channel("x", 140), day = date(2026, 1, 1), calendar = cal)
        assertTiles(single, date(2026, 1, 1))
        assertEquals(9, single.size)                  // 8 × 2.5h, then the 9th film runs to midnight with a 1.5h longer break
        assertEquals(8 * block, single.last().duration, 0.0)
        // No program is ever cut short: every slot holds its whole item (the leftover before midnight is a break).
        for (ch in lineup) {
            for (d in 0 until 14) {
                for (s in GuideGenerator.schedule(ch, day = date(2026, 1, 1 + d), calendar = cal)) {
                    assertTrue("${ch.id} cut ${s.item.title} short", s.duration >= s.item.runtime)
                }
            }
        }
        // The window is filled with the longest item that fits: a 2h and a 3.5h film, 30 min left after 7 × 3.5h.
        val mixed = Channel(id = "m", number = 2, name = "m", items = listOf(
            MediaItem(id = "long", kind = MediaItem.Kind.movie, title = "Long", runtime = 205.0 * 60),   // 3.5h slot
            MediaItem(id = "short", kind = MediaItem.Kind.movie, title = "Short", runtime = 100.0 * 60), // 2h slot
        ), order = PlayOrder.inOrder)
        for (d in 0 until 7) {
            val day = GuideGenerator.schedule(mixed, day = date(2026, 2, 1 + d), calendar = cal)
            assertTiles(day, date(2026, 2, 1 + d))
            assertTrue(day.all { it.duration >= it.item.runtime })
        }
    }

    /** Nothing airs twice in a row: not where the day's last slot is re-picked to run to midnight (say, a 181-minute western
     *  at 5:00 and again at 8:30 PM as the one 3.5-hour film that fills 8:30 to midnight), not a second copy or cut
     *  of the same film, and not across midnight. */
    @Test fun testNoBackToBackRepeats() {
        val key = GuideGenerator::repeatKey
        val repeats = mutableListOf<String>()
        fun check(ch: Channel, days: Int, start: Instant) {
            var previous: Slot? = null
            for (d in 0 until days) {
                val day = start.atZone(cal).plusDays(d.toLong()).toInstant()
                val slots = GuideGenerator.schedule(ch, day = day, calendar = cal)
                assertTiles(slots, day)
                assertTrue(slots.all { it.duration >= it.item.runtime })
                for ((a, b) in slots.zipWithNext()) if (key(a.item) == key(b.item)) repeats.add("${ch.id} day $d ${a.item.id}/${b.item.id}")
                // Never on the tape, unless all that fits a day is one film. Elsewhere only when nothing else fits the
                // last slot: nothing that repeats neither the slot before it nor what opens the next day.
                val last = previous
                if (last != null && key(last.item) == key(slots[0].item) && GuideGenerator.isContinuous(ch)) {
                    if (ch.items.filter { GuideGenerator.slotLength(it) <= 82_800 }.map(key).toSet().size > 1) {
                        repeats.add("${ch.id} midnight before day $d ${last.item.id}/${slots[0].item.id}")
                    }
                } else if (last != null && key(last.item) == key(slots[0].item)) {
                    val yesterday = GuideGenerator.schedule(ch, day = start.atZone(cal).plusDays(d - 1L).toInstant(), calendar = cal)
                    val before = yesterday.dropLast(1).lastOrNull()?.let { key(it.item) }
                    val window = last.end.secondsSince(last.start)
                    if (ch.items.any { key(it) != before && key(it) != key(last.item) && GuideGenerator.slotLength(it) <= window }) {
                        repeats.add("${ch.id} midnight before day $d ${last.item.id}/${slots[0].item.id}")
                    }
                }
                previous = slots.last()
            }
        }
        for (n in 2..6) {
            for (seed in 0 until 40) {
                val rng = SeededGenerator(seed = "repeat|$n|$seed")
                val items = (0 until n).map { i ->
                    MediaItem(id = "f$i", kind = MediaItem.Kind.movie, title = "F$i", year = 1990, runtime = (80 + (rng.next() % 130u).toInt()) * 60.0)
                }.toMutableList()
                if (seed % 2 == 1) {   // a second copy of F0: another item, same title and year
                    items.add(MediaItem(id = "f0-cut", kind = MediaItem.Kind.movie, title = "F0", year = 1990, runtime = items[0].runtime + 1800))
                }
                check(Channel(id = "r$n-$seed", number = 2, name = "r", items = items, order = if (seed % 3 == 0) PlayOrder.inOrder else PlayOrder.shuffle),
                      days = 4, start = date(2026, 3, 1))
            }
        }
        for (ch in lineup.filter { it.items.size > 1 }) check(ch, days = 14, start = date(2026, 1, 1))
        assertEquals(emptyList<String>(), repeats)

        // A channel holding nothing but copies of one film still fills the day.
        val cuts = Channel(id = "cuts", number = 2, name = "cuts", items = listOf(
            MediaItem(id = "a", kind = MediaItem.Kind.movie, title = "Alien", year = 1979, runtime = 116.0 * 60),
            MediaItem(id = "b", kind = MediaItem.Kind.movie, title = "Alien", year = 1979, runtime = 115.0 * 60),
        ))
        val day = GuideGenerator.schedule(cuts, day = date(2026, 3, 1), calendar = cal)
        assertTiles(day, date(2026, 3, 1))
        assertEquals(12, day.size)   // 2h slots back to back
        // ...even next to an item too long to ever air, instead of one slot with a 22-hour break.
        val stuck = Channel(id = "stuck", number = 2, name = "stuck", items = listOf(cuts.items[0],
            MediaItem(id = "huge", kind = MediaItem.Kind.movie, title = "Huge", year = 1990, runtime = 30.0 * 3600)))
        for (d in 0 until 4) {
            val slots = GuideGenerator.schedule(stuck, day = date(2026, 1, 1 + d), calendar = cal)
            assertTiles(slots, date(2026, 1, 1 + d))
            assertEquals(12, slots.size)
        }
        // Where a DST change skips midnight (Cairo, 2024-04-26), one day ends exactly where the next begins.
        val cairo = ZoneId.of("Africa/Cairo")
        for (ch in lineup.take(6)) {
            val (a, b, c) = (25..27).map { GuideGenerator.schedule(ch, day = ZonedDateTime.of(2024, 4, it, 12, 0, 0, 0, cairo).toInstant(), calendar = cairo) }
            assertEquals(ch.id, a.last().end, b.first().start)
            assertEquals(ch.id, b.last().end, c.first().start)
        }
    }

    /** A short program doesn't leave most of its half hour empty: the next ones in order that fit play right after it
     *  (8-minute episodes: three to a half hour, the last keeping the rest), and nothing crosses the half hour. */
    @Test fun testShortProgramsShareTheirHalfHour() {
        val eps = (1..12).map { MediaItem(id = "e$it", kind = MediaItem.Kind.episode, title = "E$it", seriesTitle = "Toons", seriesID = "toons",
                                          season = 1, episode = it, runtime = 8 * 60 + 0.4) }
        val toons = Channel(id = "toons", number = 2, name = "Toons", items = eps, order = PlayOrder.inOrder)
        val slots = GuideGenerator.schedule(toons, day = date(2026, 3, 1), calendar = cal)
        assertTiles(slots, date(2026, 3, 1))
        assertEquals(listOf(480.0, 480.0, 840.0), slots.take(3).map { it.duration })
        assertEquals(48 * 3, slots.size)
        val order = eps.map { it.id }
        for ((a, b) in slots.zipWithNext()) {   // still in order, episode after episode
            assertEquals(order.indexOf(b.item.id), (order.indexOf(a.item.id) + 1) % order.size)
        }
        assertTrue(slots.all { it.duration >= floor(it.item.runtime) })
        // Up to half its half hour (15 minutes, the pad not counted) shares it: 13-minute episodes go two to a half hour.
        val thirteen = Channel(id = "thirteen", number = 2, name = "Thirteen", items = (1..4).map {
            MediaItem(id = "t$it", kind = MediaItem.Kind.episode, title = "T$it", seriesTitle = "Thirteen", seriesID = "thirteen", season = 1, episode = it, runtime = 13 * 60.0)
        }, order = PlayOrder.inOrder)
        assertEquals(listOf(780.0, 1020.0), GuideGenerator.schedule(thirteen, day = date(2026, 3, 1), calendar = cal).take(2).map { it.duration })
        // 16 minutes is more than half its half hour: it keeps the slot to itself.
        val longer = Channel(id = "longer", number = 2, name = "Longer", items = (1..4).map {
            MediaItem(id = "l$it", kind = MediaItem.Kind.episode, title = "L$it", seriesTitle = "Longer", seriesID = "longer", season = 1, episode = it, runtime = 16 * 60.0)
        }, order = PlayOrder.inOrder)
        assertTrue(GuideGenerator.schedule(longer, day = date(2026, 3, 1), calendar = cal).all { it.duration == block })
    }

    /** Two cuts of a film are two films (titled apart, free to follow each other); two plain copies are one. */
    @Test fun testEditionsAreDifferentFilms() {
        assertEquals("Watchmen (Directors Cut)", MediaItem.title("Watchmen", "Directors Cut"))
        assertEquals("Watchmen", MediaItem.title("Watchmen", " "))
        assertEquals("Watchmen", MediaItem.title("Watchmen", null))
        assertEquals("Ultimate Version", MediaItem.edition("/films/Watchmen (2009) - {imdb-tt0409459}{edition-Ultimate Version}[Bluray-1080p].mkv"))
        assertNull(MediaItem.edition("/films/Watchmen (2009) - {imdb-tt0409459}[Bluray-1080p].mkv"))
        assertNull(MediaItem.edition(null))
        fun film(id: String, edition: String?) =
            MediaItem(id = id, kind = MediaItem.Kind.movie, title = MediaItem.title("Watchmen", edition), year = 2009, runtime = 186.0 * 60)
        assertNotEquals(GuideGenerator.repeatKey(film("a", null)), GuideGenerator.repeatKey(film("b", "Directors Cut")))
        assertEquals(GuideGenerator.repeatKey(film("a", null)), GuideGenerator.repeatKey(film("c", null)))   // a 4K copy and a 1080p copy
    }

    @Test fun testBlockRounding() {
        assertEquals(block, GuideGenerator.schedule(channel("a", 22), day = date(2026, 1, 1), calendar = cal).first().duration, 0.0)
        assertEquals(4 * block, GuideGenerator.schedule(channel("b", 95), day = date(2026, 1, 1), calendar = cal).first().duration, 0.0)
        // 30 min + the 3-minute pad spills into a second block (a real guide never jams a 30-min show into one 30-min slot).
        assertEquals(2 * block, GuideGenerator.schedule(channel("c", 30), day = date(2026, 1, 1), calendar = cal).first().duration, 0.0)
        assertEquals(block, GuideGenerator.schedule(channel("d", 27), day = date(2026, 1, 1), calendar = cal).first().duration, 0.0)
    }

    @Test fun testDSTDaysTileMidnightToMidnight() {
        for ((day, hours) in listOf(date(2026, 3, 8) to 23.0, date(2026, 11, 1) to 25.0)) {
            val slots = GuideGenerator.schedule(comedy, day = day, calendar = cal)
            assertTiles(slots, day)
            assertEquals(hours * 3600, slots.sumOf { it.duration }, 0.0)
        }
    }

    @Test fun testWindowSpanningMidnight() {
        val from = date(2026, 1, 5, 23)
        val to = date(2026, 1, 6, 1)
        val slots = GuideGenerator.schedule(comedy, from = from, to = to, calendar = cal)
        assertFalse(slots.isEmpty())
        assertTrue(slots.all { it.end > from && it.start < to })
        assertTrue(slots.any { it.start < date(2026, 1, 6) })
        assertTrue(slots.any { it.start >= date(2026, 1, 6) })
        assertTrue(slots.first().start <= from)
        assertTrue(slots.last().end >= to)
        for ((a, b) in slots.zipWithNext()) assertEquals(a.end, b.start)
        val full = GuideGenerator.schedule(comedy, day = from, calendar = cal) + GuideGenerator.schedule(comedy, day = to, calendar = cal)
        assertEquals(full.filter { it.end > from && it.start < to }, slots)
    }

    @Test fun testStatus() {
        val slot = GuideGenerator.schedule(channel("a", 22), day = date(2026, 1, 1), calendar = cal)[0]
        assertEquals(block, slot.duration, 0.0)
        assertEquals(ProgramStatus.later, GuideGenerator.status(slot, at = date(2025, 12, 31, 23, 59)))
        assertEquals(ProgramStatus.live, GuideGenerator.status(slot, at = slot.start))
        assertEquals(ProgramStatus.live, GuideGenerator.status(slot, at = date(2026, 1, 1, 0, 21)))
        assertEquals(ProgramStatus.`break`, GuideGenerator.status(slot, at = date(2026, 1, 1, 0, 22)))
        assertEquals(ProgramStatus.`break`, GuideGenerator.status(slot, at = date(2026, 1, 1, 0, 25)))
        assertEquals(ProgramStatus.past, GuideGenerator.status(slot, at = slot.end))
        assertEquals(ProgramStatus.past, GuideGenerator.status(slot, at = date(2026, 1, 1, 9)))
    }

    /** `ProgramKey` stores a slot's start; the generator must hand the same slot back from it, on every channel and across midnight. */
    @Test fun testSlotStartRoundTrip() {
        for (ch in lineup) {
            val from = date(2026, 1, 5, 22)
            val to = date(2026, 1, 6, 3)
            val slots = GuideGenerator.schedule(ch, from = from, to = to, calendar = cal)
            assertTrue(slots.size > 2)
            for (s in slots) {
                assertEquals(s, GuideGenerator.slotStartingAt(ch, startingAt = s.start, calendar = cal))
                assertEquals(s, GuideGenerator.slot(ch, at = s.start, calendar = cal))
            }
        }
        val s = GuideGenerator.schedule(comedy, day = date(2026, 1, 5), calendar = cal)[3]
        assertEquals(s, GuideGenerator.slotStartingAt(comedy, startingAt = s.start.plusSeconds(0.25), calendar = cal)) // survived JSON
        assertNull(GuideGenerator.slotStartingAt(comedy, startingAt = s.start.plusSeconds(60.0), calendar = cal))
    }

    // MARK: The tape: marathons that keep going, shows taking turns

    private fun episodes(show: String, n: Int, minutes: Double) = (1..n).map {
        MediaItem(id = "$show$it", kind = MediaItem.Kind.episode, title = "$show $it", seriesTitle = show, seriesID = show, season = 1, episode = it, runtime = minutes * 60)
    }
    private fun days(ch: Channel, from: Instant, count: Int) =
        (0 until count).map { GuideGenerator.schedule(ch, day = from.atZone(cal).plusDays(it.toLong()).toInstant(), calendar = cal) }
    /** Every slot is the next item of `order`, wrapping. */
    private fun assertInSequence(ids: List<String>, order: List<String>) {
        for ((a, b) in ids.zipWithNext()) assertEquals("$a then $b", (order.indexOf(a) + 1) % order.size, order.indexOf(b))
    }

    @Test fun testInOrderContinuesAcrossMidnight() {
        val smh = lineup.first { it.id == "series:smh" }
        assertEquals(PlayOrder.inOrder, smh.order)
        assertEquals(listOf("1-1", "1-2", "1-3", "1-4", "2-1", "2-2", "2-3", "2-4"), smh.items.map { "${it.season!!}-${it.episode!!}" })
        val nine = Channel(id = "nine", number = 2, name = "Nine", items = episodes("N", 9, 22.0), order = PlayOrder.inOrder)
        val week = days(nine, date(2026, 2, 1), 6)
        assertTrue(week.all { it.size == 48 })
        assertInSequence(week.flatten().map { it.item.id }, nine.items.map { it.id })   // each day carries on from the last
        assertEquals(3, week.map { it[0].item.id }.toSet().size)                         // 48 a day: three on from the day before
    }

    @Test fun testDSTDaysContinue() {
        val nine = Channel(id = "nine", number = 2, name = "Nine", items = episodes("N", 9, 22.0), order = PlayOrder.inOrder)
        for ((day, count) in listOf(date(2026, 3, 8) to 46, date(2026, 11, 1) to 50)) {
            val three = days(nine, day.atZone(cal).minusDays(1).toInstant(), 3)
            for ((d, slots) in three.withIndex()) assertTiles(slots, day.atZone(cal).plusDays(d - 1L).toInstant())
            assertEquals(count, three[1].size)
            assertInSequence(three.flatten().map { it.item.id }, nine.items.map { it.id })
        }
    }

    /** Where a DST change falls at local midnight, every port must agree on when that day starts, or a tape shifts for
     *  the rest of the year. Havana, 2026: March 8 has no 00:00 (it starts at 01:00, 23 hours long) and November 1's
     *  00:00 hour comes twice (it starts at the first, 25 hours long). */
    @Test fun testDayLengthsWhereDSTChangesAtMidnight() {
        val havana = ZoneId.of("America/Havana")
        val want = MutableList(364) { 86_400 }; want[66] = 82_800; want[304] = 90_000   // March 8, November 1
        assertEquals(2026 to want, GuideGenerator.dayLengths(ZonedDateTime.of(2026, 12, 31, 0, 0, 0, 0, havana)))
        val nine = Channel(id = "nine", number = 2, name = "Nine", items = episodes("N", 9, 22.0), order = PlayOrder.inOrder)
        for ((m, d, start, end) in listOf(listOf(3, 8, 1_772_946_000, 1_773_028_800), listOf(11, 1, 1_793_505_600, 1_793_595_600))) {
            val slots = GuideGenerator.schedule(nine, day = ZonedDateTime.of(2026, m, d, 12, 0, 0, 0, havana).toInstant(), calendar = havana)
            assertEquals(start.toDouble(), slots.first().start.epochSeconds, 0.0)
            assertEquals(end.toDouble(), slots.last().end.epochSeconds, 0.0)
            for ((a, b) in slots.zipWithNext()) assertEquals(a.end, b.start)
        }
    }

    @Test fun testNewYearRestartsTheTape() {
        val ch = Channel(id = "nine", number = 2, name = "Nine", items = episodes("N", 9, 22.0), order = PlayOrder.inOrder)
        // The title with the smallest draw for the channel and the year.
        fun start(y: Int) = ch.items.minBy { GuideGenerator.draw(it.id, StableHash.fnv1a("nine|$y|")) }.id
        assertNotEquals(start(2026), start(2027))
        val jan1 = GuideGenerator.schedule(ch, day = date(2027, 1, 1), calendar = cal)
        assertTiles(GuideGenerator.schedule(ch, day = date(2026, 12, 31), calendar = cal), date(2026, 12, 31)); assertTiles(jan1, date(2027, 1, 1))
        assertEquals(start(2027), jan1[0].item.id)
        assertEquals(start(2026), GuideGenerator.schedule(ch, day = date(2026, 1, 1), calendar = cal)[0].item.id)
        // December 31 steers clear of what January 1 opens with, also where 2027 starts on the episode 2026 would end on
        // (its last slot, a program or the last part of a packed half hour, goes, and the one before runs on for it).
        for (minutes in listOf(22.0, 8.0)) {
            var ranOn = 0
            for (n in 0 until 8) {
                val two = Channel(id = "two$n", number = 2, name = "Two", items = episodes("T", 2, minutes), order = PlayOrder.inOrder)
                val eve = GuideGenerator.schedule(two, day = date(2026, 12, 31), calendar = cal)
                assertTiles(eve, date(2026, 12, 31))
                assertNotEquals("$minutes $n", eve.last().item.id, GuideGenerator.schedule(two, day = date(2027, 1, 1), calendar = cal)[0].item.id)
                if (eve.last().duration > eve[eve.size - 3].duration) ranOn += 1
            }
            assertTrue("$minutes: $ranOn", ranOn in 1 until 8)
        }
    }

    @Test fun testEncoreFillsTheEveningGap() {
        val items = episodes("L", 7, 85.0) + MediaItem(id = "L8", kind = MediaItem.Kind.episode, title = "L 8", seriesTitle = "L", seriesID = "L", season = 1, episode = 8, runtime = 22.0 * 60)
        val ch = Channel(id = "encore", number = 2, name = "Encore", items = items, order = PlayOrder.inOrder)
        val order = items.map { it.id }
        val week = days(ch, date(2026, 3, 5), 6)
        val aired = mutableListOf<String>(); var encores = 0
        for ((d, slots) in week.withIndex()) {
            assertTiles(slots, date(2026, 3, 5 + d))
            assertTrue(slots.all { it.duration >= it.item.runtime })
            val ids = slots.map { it.item.id }; val n = ids.size
            if (order.indexOf(ids[n - 1]) != (order.indexOf(ids[n - 2]) + 1) % order.size) {   // an encore
                encores += 1
                assertTrue(ids[n - 1] in ids.dropLast(1))
                if (d + 1 < week.size) assertNotEquals(ids[n - 1], week[d + 1][0].item.id)
                aired += ids.dropLast(1)
            } else aired += ids
        }
        assertTrue(encores > 0)
        assertInSequence(aired, order)
        val eight = Channel(id = "eight", number = 2, name = "Eight", items = episodes("E", 8, 85.0), order = PlayOrder.inOrder)
        val dst = GuideGenerator.schedule(eight, day = date(2026, 3, 8), calendar = cal)
        assertEquals(15, dst.size)
        assertEquals(120.0 * 60, dst.last().duration, 0.0)
    }

    @Test fun testLongItemsAreSkippedOnTheTape() {
        val alien = MediaItem(id = "a", kind = MediaItem.Kind.movie, title = "Alien", year = 1979, runtime = 116.0 * 60)
        val cuts = Channel(id = "cuts", number = 2, name = "cuts", items = listOf(alien, MediaItem(id = "b", kind = MediaItem.Kind.movie, title = "Alien", year = 1979, runtime = 115.0 * 60)), order = PlayOrder.inOrder)
        val stuck = Channel(id = "stuck", number = 2, name = "stuck", items = listOf(alien, MediaItem(id = "huge", kind = MediaItem.Kind.movie, title = "Huge", year = 1990, runtime = 30.0 * 3600)), order = PlayOrder.inOrder)
        for (ch in listOf(cuts, stuck)) for ((d, slots) in days(ch, date(2026, 1, 1), 4).withIndex()) {
            assertTiles(slots, date(2026, 1, 1 + d))
            assertEquals(ch.id, 12, slots.size)
        }
    }

    @Test fun testShowsTakeTurns() {
        val a = episodes("A", 5, 22.0); val b = episodes("B", 2, 22.0); val c = episodes("C", 1, 44.0); val d = episodes("D", 3, 8.0)
        val ch = Channel(id = "turns", number = 2, name = "Turns", items = listOf(a[3], d[2], b[1], a[0], c[0], d[0], a[4], b[0], a[1], d[1], a[2]))
        assertTrue(GuideGenerator.takesTurns(ch))
        val next = mapOf("A" to "B", "B" to "C", "C" to "D", "D" to "A")
        fun show(s: Slot) = s.item.seriesID!!
        val all = mutableListOf<Slot>()
        for ((n, day) in days(ch, date(2026, 3, 1), 6).withIndex()) {
            assertTiles(day, date(2026, 3, 1 + n))
            assertTrue("${day.size} slots", day.size in 47..48)
            all += if (day.size > 1 && next[show(day[day.size - 2])] != show(day.last())) day.dropLast(1) else day   // an encore ends a day out of turn
        }
        for ((x, y) in all.zipWithNext()) assertEquals("${x.item.id} then ${y.item.id}", next[show(x)], show(y))
        for ((x, y) in all.zipWithNext()) if (show(x) == "D") { assertEquals(8.0 * 60, x.duration, 0.0); assertEquals(x.end, y.start) }
        for ((sh, eps) in listOf("A" to a, "B" to b, "C" to c, "D" to d)) assertInSequence(all.filter { show(it) == sh }.map { it.item.id }, eps.map { it.id })
    }

    @Test fun testTakesTurnsNeedsTwoShowsOfEpisodes() {
        val shuffle = lineup.first { it.id == "genre:Drama:tv" }.definition.copy(order = PlayOrder.shuffle)
        val drama = ChannelBuilder.channels(listOf(shuffle), demo)[0]
        assertFalse(GuideGenerator.takesTurns(drama))   // one show on Shuffle: the daily shuffle
        assertNotEquals(GuideGenerator.schedule(drama, day = date(2026, 1, 5), calendar = cal).map { it.item.id },
                        GuideGenerator.schedule(drama, day = date(2026, 1, 6), calendar = cal).map { it.item.id })
        assertFalse(lineup.filter { it.isMovies }.any(GuideGenerator::takesTurns))
        val films = (0 until 4).flatMap { i -> listOf(MediaItem(id = "x$i", kind = MediaItem.Kind.movie, title = "X$i", runtime = 5400.0, overview = "Santa Claus is stuck in the chimney."),
                                                      MediaItem(id = "h$i", kind = MediaItem.Kind.movie, title = "H$i", genres = listOf("Horror"), runtime = 5400.0)) }
        val festive = Channel(ChannelDefinition(id = "holiday", number = 2, name = "Holiday", tag = "", rule = listOf(RuleChip.holiday), order = PlayOrder.inOrder), films)
        assertTrue(GuideGenerator.schedule(festive, day = date(2026, 12, 25), calendar = cal).all { it.item.id.startsWith("x") })
    }

    /** An automatic channel whose episodes are all one show's plays them In order, round and round like a marathon: a
     *  genre shelf only that show has, and the TV lead channels. Two shows still take turns on Shuffle, films still
     *  shuffle, and the viewer's own Shuffle (an edit) still airs one show at random. */
    @Test fun testOneShowChannelsPlayInOrder() {
        val now = instantOf(1_800_000_000.0)   // 2027-01-15
        val y = now.atZone(ZoneId.systemDefault()).year
        fun ep(show: String, n: Int, year: Int, added: Instant?, genres: List<String>) = MediaItem(id = "$show$n", kind = MediaItem.Kind.episode,
            title = "$show $n", seriesTitle = show, seriesID = show, season = 1, episode = n, year = year, genres = genres, runtime = 1320.0, addedAt = added)
        val bowl = listOf(2, 5, 3, 1, 4).map { ep("Bowl", it, y, now, listOf("Mini-Series", "Sport")) }   // handed over out of order
        val pins = (1..4).map { ep("Pins", it, 1962, null, listOf("Sport")) }
        val films = (1..4).map { MediaItem(id = "f$it", kind = MediaItem.Kind.movie, title = "F$it", year = 1990, genres = listOf("Sport"), runtime = 5400.0) }
        val lib = bowl + pins + films
        val chans = ChannelBuilder.channels(ChannelBuilder.automaticChannels(from = lib, now = now), lib, now = now)
        fun ch(id: String) = chans.firstOrNull { it.id == id } ?: throw AssertionError("missing $id")
        // One show: the Mini-Series shelf, New This Season and Fresh Episodes (Bowl), Front Porch (Pins).
        for (id in listOf("genre:Mini-Series:tv", "lead:new-tv", "lead:just-added-tv", "lead:classic-tv")) assertEquals(id, PlayOrder.inOrder, ch(id).order)
        assertEquals(PlayOrder.shuffle, ch("genre:Sport:tv").order)   // two shows: they take turns
        assertTrue(GuideGenerator.takesTurns(ch("genre:Sport:tv")))
        for (id in listOf("genre:Sport:movies", "lead:unwatched", "year:1990")) assertEquals(id, PlayOrder.shuffle, ch(id).order)
        // Episode after episode, across midnight: E1, E2, E3, E4, E5, E1...
        val mini = ch("genre:Mini-Series:tv")
        val eps = (1..5).map { "Bowl$it" }
        assertEquals(eps, mini.items.map { it.id })
        val week = days(mini, date(2027, 1, 15), 3)
        assertTrue(week.all { it.size == 48 })
        assertInSequence(week.flatten().map { it.item.id }, eps)
        // The demo's Drama and Crime TV shelves are Precinct 9 alone; Comedy's are two shows.
        assertEquals(listOf(PlayOrder.inOrder, PlayOrder.inOrder, PlayOrder.shuffle),
                     listOf("genre:Drama:tv", "genre:Crime:tv", "genre:Comedy:tv").map { id -> lineup.first { it.id == id }.order })

        // The viewer's Shuffle wins: a new draw each day. A rename alone leaves the order automatic (the app stores an
        // edit's order only once the viewer sets it, `AppModel.updateChannel`).
        val mine = ChannelBuilder.channels(listOf(mini.definition.copy(order = PlayOrder.shuffle)), lib, now = now)[0]
        assertFalse(GuideGenerator.isContinuous(mine))
        val two = days(mine, date(2027, 1, 15), 2).map { d -> d.map { it.item.id } }
        assertNotEquals(two[0], two[1])
        assertEquals(PlayOrder.inOrder, ChannelBuilder.channels(listOf(mini.definition.copy(name = "Ten Pins")), lib, now = now)[0].order)
    }

    // MARK: New titles: a day depends only on what was there when it began

    /** A film, or episode `n` of `show`, added at `added`. */
    private fun title(id: String, show: String? = null, n: Int = 0, minutes: Int = 22, added: Instant?) =
        MediaItem(id = id, kind = if (show == null) MediaItem.Kind.movie else MediaItem.Kind.episode, title = id, seriesTitle = show, seriesID = show,
            season = show?.let { 1 }, episode = show?.let { n }, year = 1980 + n, genres = listOf("G"), runtime = minutes * 60.0, addedAt = added)

    /** Up to 30 titles more, dated from the day's first second on, change no slot of it on any channel but the ones that are
     *  there to show them, whatever the library: one show or five, a second one that turns a marathon into shows taking
     *  turns, films, short programs, episodes in the middle of a show. From the day after, a pool is what it would be had
     *  they always been there, and the tape comes round to each. */
    @Test fun testNewTitlesMoveNothingToday() {
        for (seed in 0 until 40) {
            val g = SeededGenerator(seed = "new titles $seed")
            fun some(r: IntRange) = r.first + g.nextInt(r.last - r.first + 1)
            val day = listOf(date(2026, 1, 1), date(2026, 3, 8), date(2026, 5, 17), date(2026, 12, 31))[seed % 4]; val shows = 1 + seed % 5
            fun old() = if (some(0..2) == 0) null else day.minusSeconds(some(1..300 * 86_400).toLong())
            val lib = (0 until some(4..20)).map { title("f$it", minutes = some(60..170), added = old()) }.toMutableList()
            for (s in 0 until shows) { val m = listOf(7, 22, 44)[some(0..2)]; lib += (1..some(4..12)).map { title("S${s}e$it", "S$s", it * 2, m, old()) } }
            val all = lib.toMutableList()
            for (k in 0 until some(1..30)) {
                val at = if (k == 0) day else day.plusSeconds(some(0..40 * 3600).toLong()); val s = "S${some(0..shows)}"
                val new = if (some(0..1) == 0) title("n$k", minutes = some(60..170), added = at) else title("n$k", s, some(1..25), some(5..50), at)
                all.add(some(0..all.size), new)
            }
            fun lineup(lib: List<MediaItem>): List<Channel> = listOf(
                Triple("lead:just-added", listOf(RuleChip.addedWithin(days = 60), RuleChip.movies), PlayOrder.shuffle), Triple("lead:unwatched", listOf(RuleChip.unwatched, RuleChip.movies), PlayOrder.shuffle),
                Triple("newest", listOf(RuleChip.movies), PlayOrder.newestFirst), Triple("films", listOf(RuleChip.movies), PlayOrder.shuffle), Triple("genre:G:tv", listOf(RuleChip.tv), PlayOrder.shuffle),
                Triple("custom:mix", listOf(RuleChip.genre("G")), PlayOrder.shuffle), Triple("series:S0", listOf(RuleChip.series(id = "S0", title = "S0")), PlayOrder.inOrder),
            ).mapIndexedNotNull { n, (id, rule, order) ->
                val oneShow = id == "genre:G:tv" && ChannelBuilder.isOneShow(lib.filter { it.kind == MediaItem.Kind.episode })   // as `automaticChannels` has it
                val d = ChannelDefinition(id = id, number = n, name = id, tag = "", rule = rule, order = if (oneShow) PlayOrder.inOrder else order, isCustom = id.startsWith("custom:"))
                ChannelBuilder.channels(listOf(d), lib, now = day.plusSeconds(20 * 3600)).firstOrNull()
            }
            val was = GuideGenerator.schedule(lineup(lib), day, cal); val lineup = lineup(all)
            val today = GuideGenerator.schedule(lineup, day, cal); val later = day.atZone(cal).plusDays(2).toInstant()
            for (ch in lineup) {
                assertTiles(today.getValue(ch.id), day)
                if (ChannelBuilder.airsSameDay(ch.definition)) continue
                assertEquals("$seed ${ch.id}", was[ch.id], today[ch.id])
                if (GuideGenerator.isContinuous(ch)) {
                    val turns = ch.items.groupBy { it.seriesID }.values.maxOf { it.size } * (if (ch.order == PlayOrder.inOrder) 1 else shows + 1)
                    assertEquals("$seed ${ch.id}", ch.items.map { it.id }.toSet(), days(ch, later, turns / 24 + 1).flatten().map { it.item.id }.toSet())
                } else {
                    val undated = Channel(ch.definition, ch.items.map { it.copy(addedAt = null) })
                    assertEquals("$seed ${ch.id}", days(undated, later, 1)[0].map { it.item.id }, days(ch, later, 1)[0].map { it.item.id })
                }
            }
        }
    }

    /** A new last episode follows the last there was, before the show starts over, from the day after it came: on a
     *  marathon and where shows take turns, also when the old last one had just aired at midnight. */
    @Test fun testNewLastEpisodeAirsInItsPlace() {
        val day = date(2026, 5, 17)
        for (others in listOf(emptyList(), episodes("A", 5, 22.0))) {
            var atTheEnd = 0
            for (n in 4..30) {
                val eps = (1..n + 1).map { title("N$it", "N", it, added = if (it > n) day.plusSeconds(15 * 3600) else null) }; val order = eps.map { it.id }
                fun ch(eps: List<MediaItem>) = Channel(id = "n$n", number = 2, name = "N", items = others + eps, order = if (others.isEmpty()) PlayOrder.inOrder else PlayOrder.shuffle)
                val three = days(ch(eps), day, 3); val ids = three.map { d -> d.filter { it.item.seriesID == "N" }.map { it.item.id } }
                assertEquals(days(ch(eps.dropLast(1)), day, 1)[0], three[0])
                assertInSequence(listOf(ids[0].last()) + ids[1] + ids[2], order)
                if (ids[0].last() == order[n - 1]) { atTheEnd += 1; assertEquals(order[n], ids[1][0]) }
            }
            assertTrue(atTheEnd > 0)
        }
    }

    /** A new show joins the turns the day after it came, with its first episode; the others go on where they were. So does
     *  the one show of a channel that turns from a marathon into shows taking turns that way. */
    @Test fun testNewShowJoinsTheTurnsNextDay() {
        val day = date(2026, 5, 17); val a = episodes("A", 7, 22.0); val d = episodes("D", 5, 22.0)
        val c = (1..6).map { title("C$it", "C", it, added = day.plusSeconds(15 * 3600)) }
        for (old in listOf(a + d, a)) {
            val two = days(Channel(id = "t", number = 2, name = "T", items = c + old), day, 2)
            assertEquals(days(Channel(id = "t", number = 2, name = "T", items = old, order = if (old == a) PlayOrder.inOrder else PlayOrder.shuffle), day, 1)[0], two[0])
            for (show in listOf(a, d)) if (show[0] in old) { val ids = show.map { it.id }; assertInSequence(two.flatten().map { it.item.id }.filter { it in ids }, ids) }
            val tomorrow = two[1].map { it.item }; val next = if (old == a) mapOf("A" to "C", "C" to "A") else mapOf("A" to "C", "C" to "D", "D" to "A")
            for ((x, y) in tomorrow.zipWithNext()) assertEquals("${x.id} then ${y.id}", next[x.seriesID!!], y.seriesID)
            val new = tomorrow.filter { it.seriesID == "C" }.map { it.id }
            assertEquals("C1", new[0]); assertInSequence(new, c.map { it.id })
        }
    }

    /** A server set up today has a full guide today, and goes on from it tomorrow. A channel with fewer than four titles
     *  this morning airs a new one the same day too, as do the "what's new" channels and the lists; one with four doesn't.
     *  And two channels of one new show (its marathon, a genre's) don't both begin at its first episode, also when it came
     *  one episode a day: they would air the same all year. */
    @Test fun testNewLibraryAirsToday() {
        val day = date(2026, 5, 17); val now = day.plusSeconds(20 * 3600)
        val lib = (1..8).flatMap { n -> listOf(title("f$n", minutes = 100, added = day.plusSeconds(n * 3600L)), title("N$n", "N", n, added = day.plusSeconds(n * 3600L))) }
        val chans = ChannelBuilder.channels(ChannelBuilder.automaticChannels(lib, now = now), lib, now = now); val out = GuideGenerator.schedule(chans, day, cal)
        assertTrue(chans.size > 4)
        for (ch in chans) { assertTiles(out.getValue(ch.id), day); assertTrue(ch.id, out.getValue(ch.id).map { it.item.id }.toSet().size >= 4) }
        assertInSequence(days(chans.first { it.id == "series:N" }, day, 3).flatten().map { it.item.id }, (1..8).map { "N$it" })
        for ((old, rule, airs) in listOf(Triple(3, emptyList(), true), Triple(4, emptyList(), false), Triple(4, listOf(RuleChip.addedWithin(days = 60)), true), Triple(4, listOf(RuleChip.playlist(id = "p", title = "P")), true))) {
            val ch = Channel(ChannelDefinition(id = "c", number = 2, name = "C", tag = "", rule = rule), lib.take(1) + (0 until old).map { title("old$it", minutes = 100, added = null) })
            assertEquals("$old $rule", airs, days(ch, day, 1)[0].any { it.item.id == "f1" })
            assertTrue(days(ch, day, 2)[1].any { it.item.id == "f1" })
        }
        val daily = (1..8).map { title("N$it", "N", it, added = day.plusSeconds((it - 9) * 86_400L)) }
        assertTrue((0 until 20).map { days(Channel(id = "n$it", number = 2, name = "N", items = daily, order = PlayOrder.inOrder), day, 1)[0][0].item.id }.toSet().size > 1)
    }

    /** A new channel gives most of the others another number (`ChannelBuilder.automaticChannels`). Neither moves what they air. */
    @Test fun testNewChannelMovesNothingToday() {
        val day = date(2026, 5, 17); val old = conflictLineup; val was = GuideGenerator.schedule(old, day, cal)
        val new = Channel(id = "a", number = 2, name = "A", items = old[0].items.take(3) + title("n", minutes = 95, added = day.plusSeconds(36_000)))
        val now = GuideGenerator.schedule(listOf(new) + old.mapIndexed { n, ch -> Channel(ch.definition.copy(number = 40 - n), ch.items) }, day, cal)
        for (ch in old) assertEquals(ch.id, was[ch.id], now[ch.id])
    }

    /** On Shuffle a film more or less moves only what airs after it that day. */
    @Test fun testAFilmMovesOnlyWhatFollows() {
        val films = (0 until 40).map { title("f$it", minutes = 60 + it, added = null) }
        for (n in 0 until 20) {
            val two = listOf(films, films.filter { it.id != "f$n" }).map { days(Channel(id = "films", number = 2, name = "F", items = it), date(2026, 5, 17), 1)[0] }
            val at = two[0].indexOfFirst { it.item.id == "f$n" }.let { if (it < 0) two[0].size - 1 else it }   // (the last slot steers clear of tomorrow's openers)
            assertEquals(two[0].take(at), two[1].take(at))
        }
    }

    // MARK: One program on one channel at a time

    private fun overlaps(out: Map<String, List<Slot>>): List<String> {
        val byKey = HashMap<String, MutableList<Pair<String, Slot>>>()
        for ((id, slots) in out) for (s in slots) byKey.getOrPut(GuideGenerator.repeatKey(s.item)) { mutableListOf() }.add(id to s)
        val found = mutableListOf<String>()
        for ((k, ws) in byKey) for (i in ws.indices) for (j in i + 1 until ws.size) {
            if (ws[i].first != ws[j].first && ws[i].second.start < ws[j].second.itemEnd && ws[j].second.start < ws[i].second.itemEnd) found += "$k on ${ws[i].first} and ${ws[j].first}"
        }
        return found
    }
    /** Five films: a shuffle day's last slot steers clear of the one before it and of tomorrow's two openers, so four
     *  would leave it only the film the other channel may be airing then. */
    private val conflictLineup: List<Channel> get() {
        val films = (1..5).map { MediaItem(id = "f$it", kind = MediaItem.Kind.movie, title = "F$it", year = 1990, runtime = 95.0 * 60) }
        return listOf(Channel(id = "x1", number = 10, name = "X1", items = films), Channel(id = "x2", number = 11, name = "X2", items = films),
                      lineup.first { it.id == "series:smh" }, comedy)
    }

    @Test fun testLineupNeverAirsOneThingTwiceAtOnce() {
        for (d in 0 until 7) assertEquals(emptyList<String>(), overlaps(GuideGenerator.schedule(conflictLineup, date(2026, 1, 5 + d), cal)))
        // The demo library is too small for every channel to find a free film every hour: the lineup pass still takes
        // out most of what the channels' own days would overlap.
        var solo = 0; var shared = 0
        for (d in 0 until 7) {
            val day = date(2026, 1, 5 + d)
            shared += overlaps(GuideGenerator.schedule(lineup, day, cal)).size
            solo += overlaps(lineup.associate { it.id to GuideGenerator.schedule(it, day = day, calendar = cal) }).size
        }
        assertTrue("$shared overlaps in the lineup, $solo solo", shared * 2 < solo)
        val smh = lineup.first { it.id == "series:smh" }
        val twin = (0 until 200).map { Channel(id = "custom:$it", number = 90, name = "Twin", items = smh.items, order = PlayOrder.inOrder) }
            .first { twin -> listOf(smh, twin).map { GuideGenerator.schedule(it, day = date(2026, 1, 1), calendar = cal)[0].item.id }.let { it[0] == it[1] } }
        assertTrue(overlaps(GuideGenerator.schedule(listOf(smh, twin), date(2026, 1, 5), cal)).isNotEmpty())
    }

    /** Through the lineup too, nothing airs twice in a row across midnight while a channel has anything else that fits:
     *  not where another channel airs a shuffle day's first pick at midnight, not where every other film that fits the
     *  re-picked last slot is on another channel, and not where a turns channel swaps in its day's first episode. */
    @Test fun testLineupNeverRepeatsAcrossMidnight() {
        val key = GuideGenerator::repeatKey; val lineup = this.lineup
        fun day(d: Int) = GuideGenerator.schedule(lineup, date(2026, 1, 1).atZone(cal).plusDays(d.toLong()).toInstant(), cal)
        val repeats = mutableListOf<String>(); var tonight = day(0)
        for (d in 1..60) {
            val next = day(d)
            for (ch in lineup.filter { c -> c.items.filter { GuideGenerator.slotLength(it) <= 82_800 }.map(key).toSet().size > 1 }) {
                val a = tonight[ch.id]?.lastOrNull(); val b = next[ch.id]?.firstOrNull()
                if (a != null && b != null && key(a.item) == key(b.item)) repeats.add("${ch.id} before day $d ${b.item.id}")
            }
            tonight = next
        }
        assertEquals(emptyList<String>(), repeats)
        // The marathon airs the turns channel's first A episode at midnight: C1 can't swap in when it ended the night before.
        val m5 = Channel(id = "m5", number = 2, name = "M5", items = episodes("A", 9, 22.0), order = PlayOrder.inOrder)
        val t5 = Channel(id = "t5", number = 3, name = "T5", items = episodes("A", 9, 22.0) + episodes("C", 1, 22.0))
        val jan2 = GuideGenerator.schedule(listOf(m5, t5), date(2026, 1, 2), cal).getValue("t5")
        val jan3 = GuideGenerator.schedule(listOf(m5, t5), date(2026, 1, 3), cal).getValue("t5")
        assertNotEquals(jan2.last().item.id, jan3.first().item.id)
        // Two films: the last slot steers clear of tomorrow's first only (both would leave it nothing), so it never repeats.
        for (order in listOf(PlayOrder.shuffle, PlayOrder.newestFirst)) {
            val films = (1..2).map { MediaItem(id = "f$it", kind = MediaItem.Kind.movie, title = "F$it", year = 1990, runtime = 95.0 * 60) }
            val two = Channel(id = "two", number = 4, name = "Two", items = films, order = order)
            val nights = (0..30).map { GuideGenerator.schedule(two, day = date(2026, 1, 1).atZone(cal).plusDays(it.toLong()).toInstant(), calendar = cal) }
            assertEquals("$order", 0, nights.zipWithNext().count { (a, b) -> a.last().item.id == b.first().item.id })
        }
    }

    @Test fun testTurnsSwapKeepsEachShowInOrder() {
        for (d in 0 until 7) {
            val day = date(2026, 1, 5 + d)
            val alone = GuideGenerator.schedule(comedy, day = day, calendar = cal)
            val shared = GuideGenerator.schedule(conflictLineup, day, cal).getValue(comedy.id)
            assertEquals(alone.map { it.item.id }.sorted(), shared.map { it.item.id }.sorted())
            val body = shared.dropLast(1)
            for (show in comedy.items.map(GuideGenerator::showKey).toSet()) {
                val order = comedy.items.filter { GuideGenerator.showKey(it) == show }.sortedWith(ChannelBuilder::episodeOrder).map { it.id }
                assertInSequence(body.filter { GuideGenerator.showKey(it.item) == show }.map { it.item.id }, order)
            }
        }
    }

    @Test fun testFreshChannelsComeLast() {
        val director = lineup.first { it.id.startsWith("director:") }
        val fresh = Channel(ChannelDefinition(id = "custom:new", number = 1, name = "New", tag = "", rule = listOf(RuleChip.addedWithin(30))), listOf(director.items[0]))
        // Unwatched too: its items are the signed-in user's watched state.
        val unseen = Channel(ChannelDefinition(id = "custom:unseen", number = 1, name = "Unseen", tag = "", rule = listOf(RuleChip.unwatched, RuleChip.movies)), listOf(director.items[1]))
        for (d in 0 until 3) {
            val day = date(2026, 1, 5 + d)
            assertEquals(GuideGenerator.schedule(director, day = day, calendar = cal), GuideGenerator.schedule(listOf(director, fresh, unseen), day, cal)[director.id])
        }
    }

    // MARK: ChannelBuilder

    @Test fun testAutomaticLineup() {
        val defs = ChannelBuilder.automaticChannels(from = demo)
        assertEquals(ChannelBuilder.automaticChannels(from = demo), defs)
        assertEquals(lineup.map { it.id }, defs.map { it.id })            // every automatic channel has something to air

        // Numbers: start at 2, strictly increasing, with gaps like cable channel numbers.
        assertEquals(2, defs.first().number)
        val nums = defs.map { it.number }
        assertEquals(nums.sorted(), nums); assertEquals(nums.size, nums.toSet().size)
        assertTrue(nums.zipWithNext().all { (a, b) -> (b - a) in 1..3 })
        assertTrue(nums.zipWithNext().any { (a, b) -> b - a > 1 })

        // Lead channels first (the demo library is 1978–1999 with movies added over the last ~120 days, none watched →
        // only Just Added and Unwatched).
        assertEquals("lead:just-added", defs.first().id)
        assertEquals("Just Added", defs.first().name)
        assertEquals("lead:unwatched", defs[1].id)
        assertFalse(defs.any { it.id == "lead:new-movies" })
        // The rest is scattered, not alphabetical, but identical on every call.
        val restNames = defs.drop(1).map { it.name }
        assertNotEquals(restNames.sortedWith(::swiftCompare), restNames)
        assertEquals(ChannelBuilder.automaticChannels(from = demo).drop(1).map { it.name }, restNames)

        fun def(id: String): ChannelDefinition = defs.firstOrNull { it.id == id } ?: throw AssertionError("missing $id")
        // Split genre with retro names: lots of comedy films and lots of comedy episodes.
        val cm = def("genre:Comedy:movies")
        val ct = def("genre:Comedy:tv")
        assertEquals(listOf("Funny Business", "Comedy films, 80s–90s"), listOf(cm.name, cm.tag))
        assertEquals(listOf(RuleChip.genre("Comedy"), RuleChip.years(1980, 1999), RuleChip.movies), cm.rule)
        assertEquals(listOf("Studio Audience", "Sitcoms, 80s–90s"), listOf(ct.name, ct.tag))
        assertEquals(listOf(RuleChip.genre("Comedy"), RuleChip.years(1980, 1994), RuleChip.tv), ct.rule)   // decade floor to the latest year
        assertFalse(defs.any { it.id == "genre:Comedy" })
        // Never mixed: Sci-Fi is films only (a films channel); Crime is episodes plus two films, too few for a films channel.
        val sf = def("genre:Sci-Fi:movies")
        val crime = def("genre:Crime:tv")
        assertEquals(listOf("Final Frontier", "Sci-fi films, 80s–90s"), listOf(sf.name, sf.tag))
        assertEquals(listOf(RuleChip.genre("Sci-Fi"), RuleChip.years(1980, 1997), RuleChip.movies), sf.rule)
        assertEquals("Gumshoe", crime.name)
        assertFalse(defs.any { it.id in setOf("genre:Crime", "genre:Crime:movies", "genre:Sci-Fi", "genre:Sci-Fi:tv") })
        assertTrue(ChannelBuilder.resolve(crime, demo).all { it.kind == MediaItem.Kind.episode })
        for (d in defs) assertEquals(d.id, 1, ChannelBuilder.resolve(d, demo).map { it.kind }.toSet().size)   // no automatic channel airs films and TV together
        // Marathons, directors, actors, years.
        val smh = def("series:smh")
        assertEquals(listOf("Strip Mall Heroes", "Marathon"), listOf(smh.name, smh.tag)); assertEquals(PlayOrder.inOrder, smh.order)
        assertEquals(listOf(RuleChip.series(id = "smh", title = "Strip Mall Heroes")), smh.rule)
        assertEquals(3, defs.count { it.id.startsWith("series:") })
        assertEquals(setOf("Dusty Calhoun", "Len Okonkwo", "Marguerite Vole"), defs.filter { it.id.startsWith("director:") }.map { it.name }.toSet())
        assertEquals(listOf(RuleChip.director("Marguerite Vole"), RuleChip.movies), def("director:Marguerite Vole").rule); assertEquals("Director", def("director:Marguerite Vole").tag)
        assertEquals(setOf("Dolores Finch", "Kip Navarro", "Rex Tallow"), defs.filter { it.id.startsWith("actor:") }.map { it.name }.toSet())
        assertEquals(listOf(RuleChip.actor("Rex Tallow"), RuleChip.movies), def("actor:Rex Tallow").rule); assertEquals("Actor", def("actor:Rex Tallow").tag)
        assertEquals(listOf(listOf("year:1985", "Class of ’85", "Films from 1985")), defs.filter { it.id.startsWith("year:") }.map { listOf(it.id, it.name, it.tag) })
        assertEquals(listOf(RuleChip.year(1985), RuleChip.movies), def("year:1985").rule)
        assertTrue(defs.all { !it.isCustom && it.trailerBreaks })

        // Thresholds and edge cases.
        assertEquals(listOf("lead:just-added", "lead:unwatched"), ChannelBuilder.channels(from = demo, minItems = 10).map { it.id }.filter { !it.startsWith("genre:") })   // all 20 films
        assertTrue(ChannelBuilder.channels(from = demo, minItems = 10).any { it.id == "genre:Comedy:tv" })   // too few films for a films channel: TV only
        assertEquals(emptyList<Channel>(), ChannelBuilder.channels(from = demo, minItems = 1000))
        assertEquals(emptyList<Channel>(), ChannelBuilder.channels(from = emptyList()))
        val noID = (1..4).map { i -> MediaItem(id = "n$i", kind = MediaItem.Kind.episode, title = "e$i", seriesTitle = "Orphan Show", episode = i, runtime = 1.0) }
        assertEquals(listOf("series:Orphan Show"), ChannelBuilder.channels(from = noID).map { it.id })
        assertEquals(2, ChannelBuilder.channels(from = noID).first().number)
    }

    @Test fun testYearChannelsCappedAtThreeBiggest() {
        val lib = mutableListOf<MediaItem>()
        for ((y, n) in listOf(1979 to 4, 1985 to 6, 1988 to 5, 1992 to 4, 2005 to 7)) {
            for (i in 0 until n) lib.add(MediaItem(id = "$y-$i", kind = MediaItem.Kind.movie, title = "$y $i", year = y, runtime = 5400.0))
        }
        val years = ChannelBuilder.automaticChannels(from = lib).filter { it.id.startsWith("year:") }
        assertEquals(setOf("year:1985", "year:1988", "year:2005"), years.map { it.id }.toSet())
        assertEquals(setOf("Class of ’05", "Class of ’85", "Class of ’88"), years.map { it.name }.toSet())   // scattered, so compare as a set
    }

    @Test fun testResolveHonoursEveryChip() {
        fun items(rule: List<RuleChip>, order: PlayOrder = PlayOrder.shuffle): List<MediaItem> =
            ChannelBuilder.resolve(ChannelDefinition(id = "t", number = 1, name = "t", tag = "", rule = rule, order = order), demo)
        assertEquals(setOf("m1", "m6", "m11", "m15", "m19"), items(listOf(RuleChip.genre("Horror"))).map { it.id }.toSet())
        val nineties = setOf("m5", "m7", "m8", "m12", "m17", "m18")
        val ninetiesEps = demo.filter { it.seriesID == "smh" || it.seriesID == "p9" }.map { it.id }.toSet()
        assertEquals(nineties + ninetiesEps, items(listOf(RuleChip.years(1990, 1995))).map { it.id }.toSet())
        assertEquals(setOf("m3", "m9", "m14", "m20"), items(listOf(RuleChip.director("Len Okonkwo"))).map { it.id }.toSet())
        assertEquals(listOf("m2", "m5", "m9"), items(listOf(RuleChip.actor("Bea Saltonstall"))).map { it.id })
        assertEquals(8, items(listOf(RuleChip.series(id = "p9", title = "Precinct 9 at Nine"))).size)
        assertEquals(setOf("smh"), items(listOf(RuleChip.series(id = "smh", title = "Precinct 9 at Nine"))).mapNotNull { it.seriesID }.toSet())   // id wins when an item has it
        assertEquals(8, items(listOf(RuleChip.series(id = "nope", title = "Precinct 9 at Nine"))).size)       // an id no item has (its show merged) follows the title
        assertEquals(listOf("m1", "m4", "m10", "m15"), items(listOf(RuleChip.year(1985))).map { it.id })
        assertEquals(20, items(listOf(RuleChip.movies)).size); assertEquals(24, items(listOf(RuleChip.tv)).size)
        assertEquals(8, items(listOf(RuleChip.genre("Comedy"), RuleChip.tv, RuleChip.years(1990, 1999))).size)   // every chip must match
        assertEquals(listOf(1999, 1995, 1992, 1991, 1985, 1985, 1985), items(listOf(RuleChip.genre("Comedy"), RuleChip.movies), order = PlayOrder.newestFirst).map { it.year })
        assertEquals(listOf("S1 E1", "S1 E2", "S1 E3", "S1 E4", "S2 E1", "S2 E2", "S2 E3", "S2 E4"),
            items(listOf(RuleChip.series(id = "smh", title = "")), order = PlayOrder.inOrder).map { it.seasonEpisode })
        assertEquals(emptyList<Channel>(), ChannelBuilder.channels(listOf(ChannelDefinition(id = "x", number = 1, name = "x", tag = "", rule = listOf(RuleChip.year(1900)))), demo))
    }

    @Test fun testCandidates() {
        val directors = ChannelBuilder.candidates(ChannelBuilder.CandidateKind.director, demo)
        assertEquals(listOf("Marguerite Vole 7", "Dusty Calhoun 6", "Len Okonkwo 4", "Priya Marsh 3"), directors.map { "${it.name} ${it.count}" })
        val actors = ChannelBuilder.candidates(ChannelBuilder.CandidateKind.actor, demo)
        assertEquals(listOf("Dolores Finch 9", "Kip Navarro 8", "Rex Tallow 8"), actors.take(3).map { "${it.name} ${it.count}" })
        assertEquals(List(5) { 3 }, actors.drop(3).map { it.count })
        assertEquals(3, ChannelBuilder.candidates(ChannelBuilder.CandidateKind.actor, demo, minItems = 4).size)
        val series = ChannelBuilder.candidates(ChannelBuilder.CandidateKind.series, demo)
        assertEquals(listOf("Cul-de-Sac Confidential 8", "Precinct 9 at Nine 8", "Strip Mall Heroes 8"), series.map { "${it.name} ${it.count}" })
        assertEquals(listOf("cds", "p9", "smh"), series.map { it.id })
        assertTrue(directors.all { it.id == null })
    }

    // MARK: Demo server

    @Test fun testDemoLibraryFiltersBySection() = runBlocking {
        val server = DemoMediaServer()
        val sections = server.libraries()
        assertEquals(listOf("demo-movies", "demo-tv"), sections.map { it.id })
        val all = server.libraryItems(null)
        assertEquals(44, all.size)
        val movies = server.libraryItems(listOf(sections[0]))
        assertEquals(20, movies.size); assertTrue(movies.all { it.kind == MediaItem.Kind.movie && it.libraryID == "demo-movies" })
        val tv = server.libraryItems(listOf(sections[1]))
        assertEquals(24, tv.size); assertTrue(tv.all { it.kind == MediaItem.Kind.episode && it.libraryID == "demo-tv" })
        assertTrue(all.all { it.overview?.isEmpty() == false && it.contentRating != null && it.genres.isNotEmpty() })
        assertTrue(movies.all { it.directors.size == 1 && it.actors.size == 2 })
        val trailer = server.trailer(all[0], session = "test")
        assertNull(trailer)
    }

    @Test fun testDecadeTagsPast1999() {
        assertEquals("Action, 50s–2020s", ChannelBuilder.decadeTag("Action", listOf(1955, 2024)))
        assertEquals("Drama, 2000s", ChannelBuilder.decadeTag("Drama", listOf(2001, 2009)))
        assertEquals("Comedy, 80s–90s", ChannelBuilder.decadeTag("Comedy", listOf(1983, 1991)))
    }

    @Test fun testPeopleAndSeriesChannelsAreCapped() {
        // 30 directors with 4 movies each, 30 series with 4 episodes each.
        val lib = mutableListOf<MediaItem>()
        for (d in 0 until 30) {
            for (m in 0 until 4) lib.add(MediaItem(id = "d${d}m$m", kind = MediaItem.Kind.movie, title = "M$d-$m", year = 1990, runtime = 5400.0, directors = listOf("Dir $d")))
            for (e in 0 until 4) lib.add(MediaItem(id = "s${d}e$e", kind = MediaItem.Kind.episode, title = "E$e", seriesTitle = "Show $d", seriesID = "s$d", season = 1, episode = e + 1, runtime = 1320.0))
        }
        val defs = ChannelBuilder.automaticChannels(from = lib, maxSeries = 5, maxPeople = 3)
        assertEquals(5, defs.count { it.tag == "Marathon" })
        assertEquals(3, defs.count { it.tag == "Director" })
        assertEquals(24, ChannelBuilder.automaticChannels(from = lib).count { it.tag == "Marathon" })
        // The biggest as the day began: three films more take another director's place tomorrow, not today.
        val now = instantOf(1_800_000_000.0)
        for (m in 4 until 7) lib.add(MediaItem(id = "d9m$m", kind = MediaItem.Kind.movie, title = "M9-$m", year = 1990, runtime = 5400.0, directors = listOf("Dir 9"), addedAt = now))
        for ((days, name) in listOf(0 to "Dir 0", 2 to "Dir 9")) {
            val today = ChannelBuilder.automaticChannels(from = lib, maxPeople = 1, now = now.plusSeconds(days * 86_400L))
            assertEquals(listOf(name), today.filter { it.tag == "Director" }.map { it.name })
        }
    }

    @Test fun testLeadChannelsAndRelativeChip() {
        val now = instantOf(1_800_000_000.0)   // 2027-01-15
        val y = now.atZone(ZoneId.systemDefault()).year
        val lib = mutableListOf<MediaItem>()
        for (i in 0 until 5) lib.add(MediaItem(id = "nm$i", kind = MediaItem.Kind.movie, title = "New $i", year = y - (i % 2), runtime = 5400.0))
        for (i in 0 until 5) lib.add(MediaItem(id = "nt$i", kind = MediaItem.Kind.episode, title = "Ep $i", seriesTitle = "Fresh", seriesID = "fresh", season = 1, episode = i, year = y, runtime = 1320.0))
        for (i in 0 until 5) lib.add(MediaItem(id = "old$i", kind = MediaItem.Kind.episode, title = "Old $i", seriesTitle = "Vintage", seriesID = "vin", year = 1962, runtime = 1500.0, addedAt = now.plusSeconds(-i.toDouble() * 86_400)))
        val ids = ChannelBuilder.automaticChannels(from = lib, now = now).map { it.id }
        assertEquals(listOf("lead:new-movies", "lead:new-tv", "lead:unwatched", "lead:just-added-tv", "lead:classic-tv"), ids.take(5))   // only episodes were added
        assertEquals(5, ChannelBuilder.resolve(ChannelDefinition(id = "x", number = 0, name = "", tag = "", rule = listOf(RuleChip.addedWithin(days = 60))), lib, now = now).size)
        assertEquals(3, ChannelBuilder.resolve(ChannelDefinition(id = "x", number = 0, name = "", tag = "", rule = listOf(RuleChip.addedWithin(days = 2))), lib, now = now).size)   // today, yesterday, two days ago
        // Added 60 days ago in the afternoon: on the channel all of today, off it tomorrow.
        val today = GuideGenerator.startOfDay(now, ZoneId.systemDefault()).toInstant()
        val old = MediaItem(id = "o", kind = MediaItem.Kind.movie, title = "O", runtime = 5400.0, addedAt = today.plusSeconds(-60 * 86_400L + 50_000))
        assertEquals(listOf(1, 1, 0), listOf(1L, 80_000L, 87_000L).map { ChannelBuilder.resolve(ChannelDefinition(id = "x", number = 0, name = "", tag = "", rule = listOf(RuleChip.addedWithin(days = 60))), listOf(old), now = today.plusSeconds(it)).size })
        assertEquals("Before 1970", RuleChip.years(1900, 1969).label)
    }

    /**
     * Unwatched airs the films this account hasn't seen, never a watched one or an episode, right after Just Added,
     * once there are `minItems` of them.
     */
    /** Viewer’s Choice: the viewer's favorites on two channels, films and TV, from 4 items as every automatic channel.
     *  They come last, so no other channel's number moves; one show's episodes play In
     *  order, and both give way to every other channel, as Unwatched does. */
    @Test fun testViewersChoice() {
        val now = instantOf(1_800_000_000.0)
        fun fav(lib: List<MediaItem>, ids: Set<String>) = lib.map { if (it.id in ids || it.seriesID in ids) it.copy(favorite = true) else it }
        val base = DemoMediaServer.items + (0 until 4).map {
            MediaItem(id = "xmas$it", kind = MediaItem.Kind.movie, title = "Film $it", runtime = 5400.0, overview = "Santa Claus is stuck in the chimney.")
        }
        val plain = ChannelBuilder.automaticChannels(base, now = now)
        assertEquals(plain.map { it.id }, ChannelBuilder.automaticChannels(fav(base, setOf("m1", "m2", "m3")), now = now).map { it.id })   // 3 is too few
        val lib = fav(base, setOf("m1", "m2", "m3", "m4", "smh"))
        val defs = ChannelBuilder.automaticChannels(lib, now = now)
        assertEquals(listOf("favorites:movies", "favorites:tv"), defs.takeLast(2).map { it.id })
        val before = plain.associate { it.id to it.number }
        for (d in defs) before[d.id]?.let { assertEquals(d.id, it, d.number) }   // the holiday channel's too
        val (films, tv) = defs.takeLast(2)
        assertEquals(listOf("Viewer’s Choice", "Your favorite films", "Viewer’s Choice TV", "Your favorite shows"), listOf(films.name, films.tag, tv.name, tv.tag))
        assertEquals(listOf(RuleChip.favorite, RuleChip.movies), films.rule); assertEquals(listOf(RuleChip.favorite, RuleChip.tv), tv.rule)
        assertEquals(listOf(PlayOrder.shuffle, PlayOrder.inOrder), listOf(films.order, tv.order))   // one show's episodes, as a marathon
        val chans = ChannelBuilder.channels(listOf(films, tv), lib, now)
        assertEquals(listOf("m1", "m2", "m3", "m4"), chans[0].items.map { it.id }.sorted())
        assertEquals(8, chans[1].items.size); assertTrue(chans[1].items.all { it.seriesID == "smh" })
        assertEquals(listOf(4, 4), chans.map { GuideGenerator.tier(it) })   // after Unwatched and Just Added (3), before the server's lists (5)
        assertEquals("Favorites", RuleChip.favorite.label)
        assertEquals("""{"favorite":{}}""", RuleChip.favorite.toJson().toString())
        assertEquals(RuleChip.favorite, RuleChip.fromJson(JSONObject("""{"favorite":{}}""")))
    }

    @Test fun testUnwatchedChannel() {
        val now = instantOf(1_800_000_000.0)
        fun film(id: String, watched: Boolean, added: Instant? = null) =
            MediaItem(id = id, kind = MediaItem.Kind.movie, title = id, year = 1990, runtime = 5400.0, addedAt = added, watched = watched)
        val seen = (0 until 5).map { film("seen$it", watched = true) }
        val unseen = (0 until 4).map { film("new$it", watched = false) }
        val eps = (0 until 6).map { MediaItem(id = "e$it", kind = MediaItem.Kind.episode, title = "E$it", seriesTitle = "Show", seriesID = "show", season = 1, episode = it, runtime = 1320.0) }
        assertEquals("Unwatched", RuleChip.unwatched.label)
        assertTrue(ChannelBuilder.matches(RuleChip.unwatched, unseen[0])); assertFalse(ChannelBuilder.matches(RuleChip.unwatched, seen[0]))
        val ch = ChannelBuilder.channels(from = seen + unseen + eps).first { it.id == "lead:unwatched" }
        assertEquals(listOf("Unwatched", "Films you haven’t seen"), listOf(ch.name, ch.tag))
        assertEquals(listOf(RuleChip.unwatched, RuleChip.movies), ch.definition.rule); assertEquals(PlayOrder.shuffle, ch.order)
        assertEquals(unseen.map { it.id }, ch.items.map { it.id })
        val day = GuideGenerator.schedule(ch, day = now)
        assertFalse(day.isEmpty()); assertTrue(day.all { it.item.kind == MediaItem.Kind.movie && !it.item.watched })
        assertFalse(ChannelBuilder.channels(from = seen + unseen.dropLast(1) + eps).any { it.id == "lead:unwatched" })   // 3 is too few
        val ids = ChannelBuilder.automaticChannels(from = seen + unseen + (0 until 4).map { film("add$it", watched = true, added = now) }, now = now).map { it.id }
        assertEquals(listOf("lead:just-added", "lead:unwatched"), ids.take(2))
    }

    /**
     * `watched` is required when decoding, so a library cache written before it existed is unreadable (and refetched)
     * instead of reading as all unwatched. The chip saves as {"unwatched":{}}, like the Swift and web ports.
     */
    @Test fun testWatchedAndUnwatchedChipCoding() {
        val item = MediaItem(id = "m", kind = MediaItem.Kind.movie, title = "M", runtime = 5400.0, watched = true)
        val json = item.toJson()
        assertEquals(item, MediaItem.fromJson(JSONObject(json.toString())))
        for (key in listOf("watched", "favorite")) {   // `favorite` too: a cache from before it is loaded afresh once, which fills in the stars
            val old = JSONObject(json.toString()).apply { remove(key) }
            assertThrows(JSONException::class.java) { MediaItem.fromJson(old) }
        }
        val chips = JSONArray(listOf(RuleChip.unwatched, RuleChip.movies).map { it.toJson() })
        assertEquals("""[{"unwatched":{}},{"movies":{}}]""", chips.toString())
        assertEquals(listOf(RuleChip.unwatched, RuleChip.movies), chips.objects().map { RuleChip.fromJson(it) })
    }

    /**
     * Horror and thriller channels stay grown-up: a kids' title tagged Horror (the animated Gremlins series, Gravity Falls)
     * is left off; an adult animated one (Love, Death & Robots) and an unrated live-action one stay. Other channels keep them.
     */
    @Test fun testKidsTitlesStayOffHorror() {
        fun ep(id: String, genres: List<String>, rating: String?) = MediaItem(id = id, kind = MediaItem.Kind.episode, title = id, seriesTitle = id,
            seriesID = id, season = 1, episode = 1, year = 2023, genres = genres, runtime = 1320.0, contentRating = rating)
        val gremlins = ep("gremlins", listOf("Horror", "Animation", "Comedy"), "TV-PG")
        val lib = listOf(gremlins, ep("falls", listOf("Horror", "Animation", "Family"), "TV-Y7"), ep("ldr", listOf("Horror", "Animation"), "TV-MA"),
            ep("live", listOf("Horror", "Thriller"), null))
        assertEquals(listOf("ldr", "live"), lib.filter { ChannelBuilder.matches(RuleChip.genre("Horror"), it) }.map { it.id })
        assertEquals(listOf("live"), lib.filter { ChannelBuilder.matches(RuleChip.genre("Thriller"), it) }.map { it.id })
        assertTrue(ChannelBuilder.matches(RuleChip.genre("Comedy"), gremlins))
    }

    /**
     * "Creature Feature" is a keyword search inside Horror / Sci-Fi / Action / Adventure: the right word in the wrong genre,
     * or inside another word, stays out.
     */
    @Test fun testThemeChipsAndCreatureFeature() {
        fun movie(i: Int, title: String, genres: List<String>, overview: String? = null) =
            MediaItem(id = "m$i", kind = MediaItem.Kind.movie, title = title, year = 1990, genres = genres, runtime = 5400.0, overview = overview)
        val lib = listOf(
            movie(1, "Gorgo", listOf("Horror"), "A sea monster is captured off the Irish coast."),
            movie(2, "Them!", listOf("Science Fiction"), "Giant ants, the first of the atomic creatures."),
            movie(3, "Monsters, Inc.", listOf("Animation", "Comedy"), "Scaring is their business."),   // right word, wrong genre
            movie(4, "Monster's Ball", listOf("Drama")),                                                 // title only, wrong genre
            movie(5, "Procreature", listOf("Horror")),                                                   // not at a word start
            movie(6, "Bloodlines", listOf("Horror"), "The last vampires of Sarajevo."),
            movie(7, "Kong: Skull Island", listOf("Adventure")),
            movie(9, "Kubo", listOf("Fantasy"), "A boy faces a monster."),                                   // Fantasy isn't searched
            movie(8, "Quiet", listOf("Horror"), "Nothing to see."),
        )
        val creature = ChannelBuilder.channels(from = lib).firstOrNull { it.id == "theme:monsters" }
        assertEquals("Creature Feature", creature?.name)
        assertEquals(listOf("Bloodlines", "Gorgo", "Kong: Skull Island", "Them!"), creature?.items?.map { it.title }?.sorted())
        assertEquals("Genre: Horror / Fantasy", RuleChip.anyGenre(listOf("Horror", "Fantasy")).label)
        assertEquals("Mentions: monster, kaiju, godzilla, creature…", RuleChip.keywords(listOf("monster", "kaiju", "godzilla", "creature", "zombie")).label)
    }

    /** Series chips match by id or by title, years ranges, mixed chips, and an empty rule takes the whole library. */
    @Test fun testResolveRules() {
        val now = instantOf(1_800_000_000.0)
        val noID = (1..4).map { i -> MediaItem(id = "n$i", kind = MediaItem.Kind.episode, title = "e$i", seriesTitle = "Orphan Show", episode = i, runtime = 1.0, addedAt = now) }
        val lib = demo + noID
        fun def(id: String, rule: List<RuleChip>, order: PlayOrder = PlayOrder.shuffle) =
            ChannelDefinition(id = id, number = 0, name = id, tag = "", rule = rule, order = order)
        val defs = ChannelBuilder.automaticChannels(from = lib, now = now) + listOf(
            def("orphan", listOf(RuleChip.series(id = "Orphan Show", title = "Orphan Show")), order = PlayOrder.inOrder),
            def("mixed-series", listOf(RuleChip.series(id = "smh", title = "Orphan Show"))),
            def("span", listOf(RuleChip.years(1980, 1989)), order = PlayOrder.newestFirst),
            def("classic", listOf(RuleChip.years(1900, 1969), RuleChip.tv)),
            def("added", listOf(RuleChip.addedWithin(days = 365))),
            def("added-genre", listOf(RuleChip.addedWithin(days = 365), RuleChip.genre("Comedy"), RuleChip.movies)),
            def("theme", listOf(RuleChip.anyGenre(listOf("Comedy", "Drama")), RuleChip.keywords(listOf("the", "a")))),
            def("nothing", listOf(RuleChip.genre("Nope"))),
            def("empty", emptyList()),
        )
        val brute = defs.mapNotNull { d ->
            val items = ChannelBuilder.resolve(d, lib, now = now)
            if (items.isEmpty()) null else Channel(d, items)
        }
        assertTrue(brute.any { it.id == "orphan" && it.items.size == 4 })
        assertTrue(brute.any { it.id == "mixed-series" && it.items.size == 12 })
        assertFalse(brute.any { it.id == "nothing" })
        assertTrue(brute.any { it.id == "empty" && it.items.size == lib.size })
    }
}
