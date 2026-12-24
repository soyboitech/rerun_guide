package com.rerunguide.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime

/**
 * The holiday channel: each day the nearest holiday's films, Groundhog Day back to back on February 2, and a lineup
 * that keeps every other channel's number.
 */
class HolidayTests {
    private val cal: ZoneId = ZoneId.of("America/Los_Angeles")
    private fun date(y: Int, m: Int, d: Int, h: Int = 12): Instant = ZonedDateTime.of(y, m, d, h, 0, 0, 0, cal).toInstant()
    private fun film(id: String, title: String, overview: String? = null, genres: List<String> = emptyList()) =
        MediaItem(id = id, kind = MediaItem.Kind.movie, title = title, genres = genres, runtime = 5400.0, overview = overview)
    /**
     * Four films for every holiday, by its words alone (no genre or year: they would add shelves of their own), and
     * Groundhog Day.
     */
    private val films: List<MediaItem> = listOf(
        "newYear" to "A party on New Year’s Eve.", "valentines" to "A Valentine’s card goes astray.",
        "stPatricks" to "A leprechaun wants his gold back.", "easter" to "The Easter Bunny is missing.",
        "july4" to "Fireworks on the Fourth of July.", "halloween" to "Trick or treat on the wrong street.",
        "thanksgiving" to "Home for Thanksgiving.", "christmas" to "Santa Claus is stuck in the chimney.",
    ).flatMap { (name, overview) -> (0 until 4).map { film("$name$it", "Film $it", overview = overview) } } + film("ghd", "Groundhog Day")
    private fun pick(y: Int, m: Int, d: Int, films: List<MediaItem> = this.films): String =
        Holiday.pick(films, on = date(y, m, d), calendar = cal).name

    @Test fun testDates() {
        assertEquals(listOf(420, 405, 328), listOf(2025, 2026, 2027).map { Holiday.easter.date(it).let { (m, d) -> m * 100 + d } })
        assertEquals(listOf(27, 26, 25), listOf(2025, 2026, 2027).map { Holiday.thanksgiving.date(it).second })
        assertEquals(0, Holiday.dayNumber(1970, 1, 1))
        assertEquals(20_760, Holiday.dayNumber(2026, 11, 3))
        assertEquals(2, Holiday.weekday(2026, 11, 3))   // a Tuesday
    }

    @Test fun testSeasons() {
        assertEquals("Halloween", pick(2026, 10, 1))
        assertEquals("Halloween", pick(2026, 10, 31))
        assertEquals("Thanksgiving", pick(2026, 11, 1))
        assertEquals("Thanksgiving", pick(2025, 11, 1))   // with Thanksgiving on the 27th
        assertEquals("Halloween", pick(2025, 10, 31))
        assertEquals("Thanksgiving", pick(2026, 11, 26))
        assertEquals("Christmas", pick(2026, 11, 27))   // the day after Thanksgiving
        assertEquals("Thanksgiving", pick(2025, 11, 23))   // Thanksgiving 2025 is the 27th; Christmas's season overlaps
        assertEquals("Christmas", pick(2026, 12, 25))
        assertEquals("New Year’s", pick(2026, 12, 26))
        assertEquals("New Year’s", pick(2027, 1, 1))
        assertEquals("Valentine’s Day", pick(2027, 2, 1))
        assertEquals("Valentine’s Day", pick(2027, 2, 14))
        assertEquals("St. Patrick’s Day", pick(2027, 3, 17))
        assertEquals("Easter", pick(2027, 3, 28))
        assertEquals("Fourth of July", pick(2027, 7, 4))
        assertEquals("Fourth of July", pick(2027, 7, 5))   // between seasons: the nearest one
        assertEquals("Halloween", pick(2027, 9, 10))
    }

    @Test fun testGroundhogDay() {
        assertEquals("Groundhog Day", pick(2027, 2, 2))
        assertEquals(listOf("ghd"), Holiday.pick(films, on = date(2027, 2, 2), calendar = cal).films.map { it.id })
        assertEquals("Valentine’s Day", pick(2027, 2, 2, films.filter { it.id != "ghd" }))   // without the film, the season
        assertEquals("Valentine’s Day", pick(2027, 2, 3))
        // The day is the film again and again, with its break between.
        val ch = Channel(ChannelDefinition(id = "holiday", number = 2, name = "Holiday Special", tag = "", rule = listOf(RuleChip.holiday)), films)
        val slots = GuideGenerator.schedule(ch, day = date(2027, 2, 2), calendar = cal)
        assertEquals(setOf("ghd"), slots.map { it.item.id }.toSet())
        assertEquals(date(2027, 2, 2, 0), slots.first().start)
        assertEquals(12, slots.size)
        // A cut of the film counts too.
        assertEquals("Groundhog Day", pick(2027, 2, 2, films.filter { it.id != "ghd" } + film("ghd4k", "Groundhog Day (Remastered)")))
        // The day after is Valentine's again.
        assertTrue(GuideGenerator.schedule(ch, day = date(2027, 2, 3), calendar = cal).all { it.item.id.startsWith("valentines") })
    }

    /** A holiday with too few films sits out: its days go to the nearest one that has enough. */
    @Test fun testThinHolidaysSitOut() {
        val some = films.filter { !it.id.startsWith("thanksgiving") } + film("tg", "Pieces of April", overview = "Thanksgiving dinner.")
        assertEquals("Halloween", pick(2026, 11, 10, some))
        assertEquals("Christmas", pick(2026, 11, 20, some))
        val two = films.filter { it.id.startsWith("halloween") || it.id.startsWith("christmas") }
        assertEquals("Halloween", pick(2027, 6, 1, two))
        assertEquals("Christmas", pick(2027, 2, 2, two))
    }

    /** A channel that turns up with a holiday's fourth film, today, was not there this morning, whatever it had for other
     *  holidays: it moves nothing, and airs the film. */
    @Test fun testTurnsUpToday() {
        val old = films.filter { it.id in setOf("christmas0", "christmas1", "christmas2", "halloween0", "halloween1") }
        for (d in 1..20) {
            val day = date(2026, 12, d, 0); val new = film("new", "New", overview = "Santa Claus is back.").copy(addedAt = day)
            val holiday = Channel(ChannelDefinition(id = "holiday", number = 5, name = "Holiday Special", tag = "", rule = listOf(RuleChip.holiday)), old + new)
            val other = Channel(ChannelDefinition(id = "other", number = 9, name = "Other", tag = "", rule = emptyList()), old)
            val out = GuideGenerator.schedule(listOf(holiday, other), day, cal)
            assertEquals(GuideGenerator.schedule(other, day, cal), out["other"])
            assertTrue(out.getValue("holiday").any { it.item.id == "new" })
        }
    }

    /** Romance is Valentine's and horror Halloween's, but not a kids' horror (the `RuleChip.genre` rule's own exception). */
    @Test fun testGenres() {
        assertTrue(Holiday.valentines.has(film("r", "R", genres = listOf("Romance"))))
        assertTrue(Holiday.halloween.has(film("h", "H", genres = listOf("Horror"))))
        assertFalse(Holiday.halloween.has(film("k", "K", genres = listOf("Horror", "Family"))))
        assertTrue(Holiday.halloween.has(film("k2", "K2", overview = "A Halloween night out.", genres = listOf("Horror", "Family"))))
        assertFalse(Holiday.christmas.has(MediaItem(id = "e", kind = MediaItem.Kind.episode, title = "A Christmas Special", runtime = 1500.0)))   // films only
        assertFalse(Holiday.easter.has(film("w", "W", overview = "Eastern Europe, 1946.")))   // Easter's words are phrases
        assertFalse(Holiday.halloween.has(film("j", "J", overview = "A jack-of-all-trades.")))
        assertTrue(Holiday.christmas.has(film("é", "É", overview = "Noël: «Christmas»")))   // after a two-byte non-letter
        assertFalse(Holiday.christmas.has(film("ü", "Ü", overview = "Noëlëchristmas")))   // after a two-byte letter
    }

    /**
     * Die Hard (1988) and Gremlins (1984) are Christmas films by name, whatever their overview says, in any cut; a sequel
     * or a film of the same title from another year is not.
     */
    @Test fun testNamedFilms() {
        fun film(title: String, year: Int?) =
            MediaItem(id = title, kind = MediaItem.Kind.movie, title = title, year = year, runtime = 7200.0, overview = "A cop in a tower.")
        assertTrue(Holiday.christmas.has(film("Die Hard", 1988)))
        assertTrue(Holiday.christmas.has(film("Die Hard (Extended Cut)", 1988)))
        assertTrue(Holiday.christmas.has(film("Gremlins", 1984)))
        assertFalse(Holiday.christmas.has(film("Die Hard", 2031)))
        assertFalse(Holiday.christmas.has(film("Die Hard", null)))
        assertFalse(Holiday.christmas.has(film("Die Hard with a Vengeance", 1995)))
        assertFalse(Holiday.christmas.has(film("Gremlins 2: The New Batch", 1990)))
        assertFalse(Holiday.halloween.has(film("Die Hard", 1988)))
        assertFalse(Holiday.christmas.has(MediaItem(id = "e", kind = MediaItem.Kind.episode, title = "Die Hard", year = 1988, runtime = 1500.0)))
        assertTrue(Holiday.isGroundhogDay(film("Groundhog Day (Remastered)", 1993)))
        assertFalse(Holiday.isGroundhogDay(film("Groundhog Daydream", 1993)))
        // Hardware (1990) only has "a bizarre Christmas present" in it: Halloween's as a horror film, never Christmas's.
        fun hardware(year: Int) = MediaItem(id = "hw", kind = MediaItem.Kind.movie, title = "Hardware (Remastered)", year = year,
            genres = listOf("Horror"), runtime = 5641.0, overview = "A bizarre Christmas present.")
        assertFalse(Holiday.christmas.has(hardware(1990)))
        assertTrue(Holiday.halloween.has(hardware(1990)))
        assertTrue(Holiday.christmas.has(hardware(2031)))
        assertFalse(Holiday.christmas.has(MediaItem(id = "fr", kind = MediaItem.Kind.movie, title = "Frozen", year = 2013, runtime = 6120.0, overview = "His reindeer Sven.")))
        // Three Christmas films by their words and Die Hard make four: enough for Christmas to have its days.
        val three = (0 until 3).map { film("c$it", "C$it", overview = "Santa Claus is stuck in the chimney.") }
        assertEquals(setOf("c0", "c1", "c2", "Die Hard"),
            Holiday.pick(three + film("Die Hard", 1988), on = date(2026, 12, 6), calendar = cal).films.map { it.id }.toSet())
    }

    /**
     * Films kept off a holiday by name, a year either way; a Christmas film is not Valentine's or Halloween's by its genre
     * alone, but is by its words; and When Harry Met Sally is New Year's.
     */
    @Test fun testNotNamedFilms() {
        fun film(title: String, year: Int, genre: String, overview: String = "") =
            MediaItem(id = title, kind = MediaItem.Kind.movie, title = title, year = year, genres = listOf(genre), runtime = 7200.0, overview = overview)
        assertFalse(Holiday.newYear.has(film("Fruitvale Station", 2013, "Drama", "The early hours of New Year's Day 2009.")))
        assertFalse(Holiday.valentines.has(film("Leprechaun 3", 1995, "Romance")))
        assertTrue(Holiday.stPatricks.has(film("Leprechaun 3", 1995, "Romance")))
        assertFalse(Holiday.easter.has(film("The Coffee Table", 2022, "Horror", "Jesus and María are a couple.")))
        assertFalse(Holiday.easter.has(film("The Coffee Table", 2023, "Horror", "Jesus and María are a couple.")))
        assertTrue(Holiday.easter.has(film("The Coffee Table", 2031, "Horror", "Jesus and María are a couple.")))
        assertFalse(Holiday.easter.has(film("The Jesus Rolls", 2019, "Comedy")))
        assertFalse(Holiday.easter.has(film("Ready Player One", 2018, "Adventure", "The first to find his Easter Egg.")))
        assertFalse(Holiday.july4.has(film("Vengeance: A Love Story", 2017, "Crime", "After midnight on the Fourth of July.")))
        assertFalse(Holiday.halloween.has(film("Come and See", 1985, "Horror")))
        assertFalse(Holiday.halloween.has(film("Salò, or the 120 Days of Sodom", 1976, "Horror")))
        assertTrue(Holiday.newYear.has(film("When Harry Met Sally...", 1989, "Romance")))
        assertFalse(Holiday.valentines.has(film("Four Christmases", 2008, "Romance")))
        assertTrue(Holiday.christmas.has(film("Four Christmases", 2008, "Romance")))
        assertFalse(Holiday.halloween.has(film("Krampus", 2015, "Horror", "He turns his back on Christmas.")))
        assertTrue(Holiday.halloween.has(film("Terrifier 3", 2024, "Horror", "Five years after the Halloween massacre, it is Christmas.")))
    }

    /** The channel follows the new arrivals, and only when some holiday has enough films. The channels right behind it step
     *  up to make room; every other keeps its number. */
    @Test fun testLineup() {
        val now = date(2026, 12, 1)
        val base = DemoMediaServer.items.filter { "Horror" !in it.genres }   // the demo's horror is Halloween's
        val plain = ChannelBuilder.automaticChannels(base, now = now)
        assertFalse(plain.any { it.id == "holiday" })
        val festive = ChannelBuilder.automaticChannels(base + films, now = now)
        val i = festive.indexOfFirst { it.id == "holiday" }; val h = festive[i]
        assertEquals(listOf("holiday", "Holiday Special", "Films for the nearest holiday"), listOf(h.id, h.name, h.tag))
        assertEquals(listOf(RuleChip.holiday), h.rule)
        assertEquals(listOf("Nearest holiday"), h.rule.map { it.label })
        assertEquals(plain.map { it.id }, festive.filter { it.id != "holiday" }.map { it.id })
        assertEquals(plain.last { it.id in setOf("lead:new-movies", "lead:new-tv", "lead:just-added", "lead:unwatched", "lead:just-added-tv") }.id, festive[i - 1].id)
        assertEquals(festive[i - 1].number + 1, h.number)
        assertTrue(festive.zipWithNext().all { (a, b) -> a.number < b.number })
        assertEquals(plain.take(i).map { it.number }, festive.take(i).map { it.number })
        val moved = festive.drop(i + 1).zip(plain.drop(i)).takeWhile { (a, b) -> a.number != b.number }.size
        assertEquals(plain.drop(i + moved).map { it.number }, festive.drop(i + 1 + moved).map { it.number })
        assertTrue(moved < 8)
        val ch = ChannelBuilder.channels(listOf(h), base + films, now = now)[0]
        assertEquals(films.size, ch.items.size)   // every holiday's films, Groundhog Day too; the day picks
        assertFalse(ch.items.any { it.kind == MediaItem.Kind.episode })
    }
}
