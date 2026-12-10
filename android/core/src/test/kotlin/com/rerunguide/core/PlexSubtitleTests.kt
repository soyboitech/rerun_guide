package com.rerunguide.core

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.InetSocketAddress
import java.net.URI
import java.net.URLDecoder
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap

/**
 * Plex subtitles for the player's program: a text subtitle comes as WebVTT in the playlist instead of burned into the
 * picture, the Settings' Off writes nothing to the account, and the Settings' pick is put back after the decision. The
 * server is a local stand-in that answers `routes` by path, and `turns` ahead of them in turn (the last one again and
 * again), after `delays` (ms) for a path; it records each request's method, path and query, read after `tracks` has read
 * the film as every load does first.
 */
class PlexSubtitleTests {
    private val routes = ConcurrentHashMap<String, String>()
    private val turns = ConcurrentHashMap<String, List<String>>()
    private val delays = ConcurrentHashMap<String, Long>()
    private val seen = Collections.synchronizedList(mutableListOf<Triple<String, String, String>>())
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        createContext("/") { ex ->
            val path = ex.requestURI.path
            seen.add(Triple(ex.requestMethod, path, ex.requestURI.rawQuery ?: ""))
            val body = turns[path]?.also { if (it.size > 1) turns[path] = it.drop(1) }?.first() ?: routes[path]
            delays[path]?.let { Thread.sleep(it) }
            if (body == null) { ex.sendResponseHeaders(404, -1); ex.close() }
            else { val b = body.toByteArray(); ex.sendResponseHeaders(200, if (b.isEmpty()) -1 else b.size.toLong()); ex.responseBody.use { it.write(b) } }
        }
        start()
    }
    private val base = "http://127.0.0.1:${server.address.port}"
    private val film = MediaItem(id = "7", kind = MediaItem.Kind.movie, title = "Night Shift", runtime = 5400.0)
    private val decisionPath = "/video/:/transcode/universal/decision"

    @After fun stop() { server.stop(0) }

    /** The film's subtitles: English SRT 11, PGS 12, ASS 13; `selected` is the one the account has selected. */
    private fun streams(selected: Int?): String {
        val subs = listOf(11 to "srt", 12 to "pgs", 13 to "ass").joinToString(",") { (id, codec) ->
            """{"id":$id,"streamType":3,"codec":"$codec","languageCode":"eng"${if (id == selected) ",\"selected\":true" else ""}}"""
        }
        return """{"MediaContainer":{"Metadata":[{"Media":[{"Part":[{"id":99,"Stream":[{"id":1,"streamType":1},""" +
            """{"id":2,"streamType":2,"selected":true},$subs]}]}]}]}}"""
    }

    /** A decision whose part names subtitle `id` (as `how`), or no subtitle stream at all. */
    private fun decision(id: Int?, how: String = "copy"): String {
        val sub = id?.let { """,{"id":"$it","streamType":3,"decision":"$how","location":"segments-subs"}""" } ?: ""   // string ids, as the server sends them here
        return """{"MediaContainer":{"generalDecisionCode":1001,"Metadata":[{"Media":[{"Part":[{"Stream":[{"id":"1","streamType":1}$sub]}]}]}]}}"""
    }

    private fun client(selected: Int?, decisions: List<String>): PlexClient {
        routes.clear(); routes += mapOf("/library/metadata/7" to streams(selected), "/library/parts/99" to "")
        turns.clear(); turns[decisionPath] = decisions
        return PlexClient(base, "t", "test")
    }

    /** The requests so far: "PUT subtitleStreamID=11", "decision", or the path. */
    private fun calls(): List<String> = seen.toList().map { (method, path, query) ->
        if (method == "PUT") "PUT " + query.split("&").filter { !it.startsWith("allParts=") }.joinToString("&")
        else if (path.endsWith("/decision")) "decision" else path
    }

    private class Load(val src: PlaybackSource, val calls: List<String>, val query: Map<String, String>)

    /** `sel` for the film whose account has `selected`, with the decisions answered in turn: the source and the requests
     *  after the read. */
    private suspend fun load(sel: TrackSelection, selected: Int? = null, decisions: List<String>, session: String = "watch"): Load {
        val plex = client(selected, decisions)
        plex.tracks(film)   // as every load does; the guide's preview after a viewing finds the film kept
        seen.clear()
        val src = plex.playbackSource(film, 600.0, session, sel)
        val query = URI(src.url).rawQuery.split("&").associate {
            URLDecoder.decode(it.substringBefore("="), "UTF-8") to URLDecoder.decode(it.substringAfter("=", ""), "UTF-8")
        }
        return Load(src, calls(), query)
    }

    private fun settings(s: TrackSelection.Subtitle) = TrackSelection(subtitle = s, bySettings = true)
    private fun track(id: String) = TrackSelection.Subtitle.track(id)
    private fun vtt(q: Map<String, String>) = q["X-Plex-Client-Profile-Extra"]?.contains("container=webvtt&subtitleCodec=webvtt") == true

    /** The subtitle Plex selected itself (the Settings' Forced only): an SRT comes as text, nothing is PUT. Nothing in play,
     *  a selected PGS, and the guide's preview ask exactly what they asked before. */
    @Test fun testTheServersOwnChoice() = runBlocking {
        val srt = load(settings(TrackSelection.Subtitle.auto), selected = 11, decisions = listOf(decision(11)))
        assertEquals(listOf("decision"), srt.calls)
        assertTrue(vtt(srt.query)); assertNull(srt.query["subtitles"]); assertTrue(srt.src.subtitleInPlaylist)
        val base = listOf("path", "mediaIndex", "partIndex", "protocol", "directPlay", "directStream", "fastSeek", "offset", "session",
            "X-Plex-Client-Identifier", "X-Plex-Token", "X-Plex-Platform", "X-Plex-Product", "X-Plex-Version", "X-Plex-Client-Profile-Extra")
        for ((name, l) in listOf("none" to load(settings(TrackSelection.Subtitle.auto), decisions = listOf(decision(null))),
                                 "pgs" to load(settings(TrackSelection.Subtitle.auto), selected = 12, decisions = listOf(decision(12, "burn"))),
                                 "preview" to load(TrackSelection(), selected = 11, decisions = listOf(decision(11)), session = "preview"))) {
            assertEquals(name, (base + if (name == "preview") listOf("maxVideoBitrate", "videoResolution") else emptyList()).toSet(), l.query.keys)   // the preview's cap
            assertFalse(name, vtt(l.query)); assertFalse(name, l.src.subtitleInPlaylist)
            assertEquals(name, listOf("decision"), l.calls)
        }
    }

    /** The Settings' pick is PUT, asked for, and the account's own put back (none: "0"); one the account has selected
     *  already is not PUT at all. The viewer's pick in the banner stays, as in Plex's own apps. */
    @Test fun testTheSettingsPickIsPutBack() = runBlocking {
        val none = load(settings(track("11")), decisions = listOf(decision(11)))
        assertEquals(listOf("PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"), none.calls)
        assertEquals("auto", none.query["subtitles"]); assertTrue(vtt(none.query)); assertTrue(none.src.subtitleInPlaylist)
        val pgs = load(settings(track("11")), selected = 12, decisions = listOf(decision(11)))
        assertEquals(listOf("PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=12"), pgs.calls)
        val same = load(settings(track("11")), selected = 11, decisions = listOf(decision(11)))
        assertEquals(listOf("decision"), same.calls)
        val viewer = load(TrackSelection(subtitle = track("11")), decisions = listOf(decision(11)))
        assertEquals(listOf("PUT subtitleStreamID=11", "decision"), viewer.calls)
        assertTrue(viewer.src.subtitleInPlaylist)
    }

    /** A decision without the pick: another load of this film (here, or on another device of the account) put its pick
     *  back between, or PUT its own. The pick once more, then the subtitle read before goes back; the first decision's only
     *  when the read already showed the pick. Missed twice, the subtitle counts as not in the playlist. The viewer's pick
     *  is asked for again and stays. */
    @Test fun testAnotherPickInTheDecision() = runBlocking {
        // Another device's Settings pick (12) landed between our PUT and our decision: the "none" read before goes back.
        val once = load(settings(track("11")), decisions = listOf(decision(12), decision(11)))
        assertEquals(listOf("PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"), once.calls)
        assertTrue(once.src.subtitleInPlaylist)
        val viewer = load(TrackSelection(subtitle = track("11")), decisions = listOf(decision(12), decision(11)))
        assertEquals(listOf("PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision"), viewer.calls)
        val ours = load(settings(track("11")), selected = 11, decisions = listOf(decision(12), decision(11)))
        assertEquals(listOf("decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=12"), ours.calls)
        // The first decision named none, as the other load put the account's "none" back: that is what goes back.
        val race = load(settings(track("11")), selected = 11, decisions = listOf(decision(null), decision(11)))
        assertEquals(listOf("decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"), race.calls)
        // A first answer that can't be read tells nothing: the subtitle read before goes back.
        val unread = load(settings(track("11")), selected = 12, decisions = listOf("oops", decision(11)))
        assertEquals(listOf("PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=12"), unread.calls)
        val twice = load(settings(track("11")), decisions = listOf(decision(null), decision(12)))
        assertEquals(listOf("PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"), twice.calls)
        assertFalse(twice.src.subtitleInPlaylist)
    }

    /** An answer that can't be read tells nothing: the text the request asked for is looked for in the playlist, and the
     *  subtitle read before goes back. */
    @Test fun testAnUnreadableDecision() = runBlocking {
        val own = load(settings(TrackSelection.Subtitle.auto), selected = 11, decisions = listOf("oops"))
        assertEquals(listOf("decision"), own.calls); assertTrue(vtt(own.query)); assertTrue(own.src.subtitleInPlaylist)
        val pick = load(settings(track("11")), decisions = listOf("oops"))
        assertEquals(listOf("PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"), pick.calls)
        assertTrue(pick.src.subtitleInPlaylist)
    }

    /** A load cancelled before its unit sends nothing; one cancelled during the decision asks no second decision (that
     *  would end the stream the next channel's load is starting under the same session), only puts back. */
    @Test fun testACancelledLoadAsksNoMore() = runBlocking {
        val plex = client(selected = null, decisions = listOf(decision(11)))
        plex.tracks(film)
        seen.clear()
        launch { cancel(); plex.playbackSource(film, 600.0, "watch", settings(track("11"))) }.join()
        assertEquals(emptyList<String>(), calls())
    }

    /** The picks, the decision and the put-back are one unit: a load cancelled during the decision (which misses here)
     *  still puts the account's pick back, asks nothing more, and the next read of the film waits for it. */
    @Test fun testOneUnitPerFilm() = runBlocking {
        val plex = client(selected = null, decisions = listOf(decision(12)))
        plex.tracks(film)
        seen.clear(); delays[decisionPath] = 400
        val first = launch { plex.playbackSource(film, 600.0, "watch", settings(track("11"))) }
        delay(150)
        first.cancel()
        plex.tracks(film)
        assertEquals(listOf("PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0", "/library/metadata/7"), calls())
        first.join()
    }

    /** Burned in after all: not in the playlist. ASS and picture subtitles are asked burned in, as before. */
    @Test fun testBurnedIn() = runBlocking {
        val burned = load(settings(track("11")), decisions = listOf(decision(11, "burn")))
        assertFalse(burned.src.subtitleInPlaylist)
        val ass = load(settings(track("13")), decisions = listOf(decision(13, "burn")))
        assertEquals("burn", ass.query["subtitles"]); assertFalse(vtt(ass.query)); assertFalse(ass.src.subtitleInPlaylist)
        assertEquals(listOf("PUT subtitleStreamID=13", "decision", "PUT subtitleStreamID=0"), ass.calls)
    }

    /** Off by the Settings (the subtitle retry's Off keeps that flag) writes nothing: `skipSubtitles=1` alone. Off by the
     *  viewer is PUT, as in Plex's own apps. */
    @Test fun testOff() = runBlocking {
        val quiet = load(settings(TrackSelection.Subtitle.off), selected = 11, decisions = listOf(decision(null)))
        assertEquals(listOf("decision"), quiet.calls); assertEquals("1", quiet.query["skipSubtitles"]); assertFalse(vtt(quiet.query))
        val viewer = load(TrackSelection(subtitle = TrackSelection.Subtitle.off), selected = 11, decisions = listOf(decision(null)))
        assertEquals(listOf("PUT subtitleStreamID=0", "decision"), viewer.calls)
    }

    /** A decision whose subtitle part is odd still refuses; an odd refusal part still names the subtitle. */
    @Test fun testTheTwoReadsStayApart() = runBlocking {
        val odd = """{"MediaContainer":{"generalDecisionCode":2013,"Metadata":[{"Media":[{"Part":[{"Stream":[{"id":"x","streamType":3}]}]}]}]}}"""
        assertNull(PlexClient.decidedSubtitle(odd.toByteArray()))
        assertNull(PlexClient.decidedSubtitle("oops".toByteArray()))
        val none = PlexClient.decidedSubtitle(decision(null).toByteArray())   // read, and no subtitle in it
        assertNotNull(none); assertNull(none?.first)
        try { load(settings(TrackSelection.Subtitle.auto), selected = 11, decisions = listOf(odd)); fail("played") }
        catch (e: MediaServerError.refused) { assertEquals("This Plex server won’t stream to this account away from home.", e.localizedMessage) }
        val subtitleOnly = """{"MediaContainer":{"generalDecisionCode":"odd","Metadata":[{"Media":[{"Part":[{"Stream":[{"id":11,"streamType":3,"decision":"copy"}]}]}]}]}}"""
        assertEquals(11, PlexClient.decidedSubtitle(subtitleOnly.toByteArray())?.first)
    }
}
