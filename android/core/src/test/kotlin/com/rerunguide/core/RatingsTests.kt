package com.rerunguide.core

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetSocketAddress
import java.util.Collections

/** Ratings and favorites as the servers send them, from a local stand-in. One body answers every request to its path (the
 *  query aside), so it holds a show, a film and an episode at once. */
class RatingsTests {
    private val queries = Collections.synchronizedList(mutableListOf<String>())
    private val bodies = mapOf(
        // A rating sent as a string still counts; any other odd value is no rating, never a failed page.
        "/library/sections/1/all" to """{"MediaContainer":{"size":5,"totalSize":5,"Metadata":[
              {"ratingKey":"s1","title":"Show","userRating":8},
              {"ratingKey":"m1","title":"Rated","duration":6000000,"audienceRating":7.9,"rating":6.1,"userRating":10},
              {"ratingKey":"m2","title":"Odd","duration":6000000,"audienceRating":"7.5","userRating":"Infinity"},
              {"ratingKey":"m3","title":"Critics","duration":6000000,"audienceRating":{"x":1},"rating":5,"userRating":7.9},
              {"ratingKey":"e1","title":"Pilot","duration":1320000,"audienceRating":8.2,"grandparentRatingKey":"s1","grandparentTitle":"Show"}]}}""",
        "/Users/u1/Items" to """{"TotalRecordCount":4,"Items":[
              {"Id":"s1","Name":"Show","Type":"Series","UserData":{"IsFavorite":true}},
              {"Id":"m1","Name":"Rated","Type":"Movie","RunTimeTicks":60000000000,"CommunityRating":7.4,"UserData":{"IsFavorite":true}},
              {"Id":"m2","Name":"Odd","Type":"Movie","RunTimeTicks":60000000000,"CommunityRating":"8","UserData":{"Played":true}},
              {"Id":"e1","Name":"Pilot","Type":"Episode","SeriesId":"s1","SeriesName":"Show","RunTimeTicks":13200000000,"CommunityRating":9}]}""",
    )
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        createContext("/") { ex ->
            queries.add(ex.requestURI.rawQuery ?: "")
            val b = (bodies[ex.requestURI.path] ?: "{}").toByteArray(); ex.sendResponseHeaders(200, b.size.toLong()); ex.responseBody.use { it.write(b) }
        }
        start()
    }
    private val base = "http://127.0.0.1:${server.address.port}"

    @After fun stop() { server.stop(0) }

    @Test fun testPlex() {
        val plex = PlexClient(base, "tok", "dev")
        val films = runBlocking { plex.libraryItems(listOf(LibrarySection("1", "Films", LibrarySection.Kind.movies))) }
        assertEquals(listOf("m1", "m2", "m3", "e1"), films.map { it.id })   // as a film section reads them; the show has no duration
        assertEquals(listOf(7.9, 7.5, 5.0, 8.2), films.map { it.rating })   // m3: an odd audienceRating, so the critics' rating
        assertEquals(listOf(true, false, false, false), films.map { it.favorite })
        val pilot = runBlocking { plex.libraryItems(listOf(LibrarySection("1", "TV", LibrarySection.Kind.shows))) }.first { it.id == "e1" }
        assertTrue(pilot.favorite)   // the show is rated four stars
        assertNull(pilot.rating)   // films only, though the episode has one
    }

    @Test fun testJellyfinAndEmby() {
        for (kind in listOf(ServerKind.jellyfin, ServerKind.emby)) {
            queries.clear()
            val items = runBlocking { JellyfinClient(base, "tok", "u1", "dev", kind).libraryItems(listOf(LibrarySection("v1", "All", LibrarySection.Kind.movies))) }
            fun item(id: String) = items.first { it.id == id }
            assertEquals("$kind", 7.4, item("m1").rating)
            assertTrue("$kind", item("m1").favorite)
            assertEquals("$kind", 8.0, item("m2").rating)
            assertFalse("$kind", item("m2").favorite)
            assertNull("$kind", item("e1").rating)   // films only
            assertTrue("$kind", item("e1").favorite)   // its show is a favorite
            val movies = queries.filter { "IncludeItemTypes=Movie" in it }
            assertTrue("$kind", movies.isNotEmpty() && movies.all { "CommunityRating" in it })
        }
    }
}
