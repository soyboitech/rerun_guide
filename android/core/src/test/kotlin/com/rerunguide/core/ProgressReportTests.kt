package com.rerunguide.core

import com.sun.net.httpserver.Headers
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import java.net.InetSocketAddress
import java.util.Collections

/** `report`: what each server's own apps send while a program plays. The servers are one local stand-in that records
 *  every request with its body, and answers PlaybackInfo as a server that transcodes does: one source, a play session,
 *  the account's two default streams. The rule that decides when (AppModelWatch) needs the app: the web's
 *  progress-report.test.ts covers it. */
class ProgressReportTests {
    private class Seen(val method: String, val path: String, val query: String?, val headers: Headers, val body: String)
    private val seen = Collections.synchronizedList(mutableListOf<Seen>())
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        createContext("/") { ex ->
            seen.add(Seen(ex.requestMethod, ex.requestURI.path, ex.requestURI.rawQuery, ex.requestHeaders, ex.requestBody.readBytes().decodeToString()))
            val b = (if (ex.requestURI.path.endsWith("/PlaybackInfo")) """{"PlaySessionId":"ps1","MediaSources":[{"Id":"src9",
                "SupportsDirectPlay":false,"TranscodingUrl":"/videos/m9/master.m3u8?a=1","DefaultAudioStreamIndex":2,"DefaultSubtitleStreamIndex":4}]}"""
                else "{}").toByteArray()
            ex.sendResponseHeaders(200, b.size.toLong()); ex.responseBody.use { it.write(b) }
        }
        start()
    }
    private val base = "http://127.0.0.1:${server.address.port}"
    private val film = MediaItem(id = "m9", kind = MediaItem.Kind.movie, title = "Film", runtime = 6000.0)

    @After fun stop() { server.stop(0) }

    @Test fun testPlexTimelineUnderTheStreamsOwnSession() {
        for ((event, state) in listOf(PlaybackReport.start to "playing", PlaybackReport.playing to "playing", PlaybackReport.paused to "paused", PlaybackReport.stop to "stopped")) {
            seen.clear()
            runBlocking { PlexClient(base, "tok", "dev").report(event, film, 61.5, "watch") }
            assertEquals(state, 1, seen.size)
            val r = seen[0]
            assertEquals(state, "GET", r.method)
            assertEquals(state, "/:/timeline", r.path)
            assertEquals(state, "ratingKey=m9&key=%2Flibrary%2Fmetadata%2Fm9&identifier=com.plexapp.plugins.library&state=$state&time=61500&duration=6000000", r.query)
            assertEquals(state, "dev-watch", r.headers.getFirst("X-Plex-Session-Identifier"))
            assertEquals(state, "tok", r.headers.getFirst("X-Plex-Token"))
        }
    }

    /** The reports `block` made, as JSON objects with their path, in order. */
    private fun reports(kind: ServerKind = ServerKind.jellyfin, block: suspend (JellyfinClient) -> Unit): List<JSONObject> {
        seen.clear()
        runBlocking { block(JellyfinClient(base, "tok", "u1", "dev", kind)) }
        return seen.filter { it.path.startsWith("/Sessions/Playing") }.map {
            assertEquals("POST", it.method)
            JSONObject(it.body).put("path", it.path)
        }
    }

    @Test fun testJellyfinAndEmbyNameTheStreamAndItsPlaySessionOnlyWhileItRuns() {
        for (kind in listOf(ServerKind.jellyfin, ServerKind.emby)) {
            val got = reports(kind) { jf ->
                jf.playbackSource(film, 0.0, "watch", TrackSelection())
                jf.report(PlaybackReport.start, film, 61.5, "watch")
                jf.report(PlaybackReport.playing, film, 71.5, "watch")
                jf.report(PlaybackReport.stop, film, 75.0, "watch")   // its play session still held (a skip to live plays on): named, it would end the stream
                jf.stopPlayback("watch")   // a reload or Home: the reports go on without the play session
                jf.report(PlaybackReport.paused, film, 75.0, "watch")
            }
            val k = "$kind"
            assertEquals(k, listOf("/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped", "/Sessions/Playing/Progress"), got.map { it.getString("path") })
            for (o in got) assertEquals(k, listOf("m9", "src9"), listOf(o.getString("ItemId"), o.getString("MediaSourceId")))
            assertEquals(k, listOf(615_000_000L, 715_000_000L, 750_000_000L, 750_000_000L), got.map { it.getLong("PositionTicks") })
            assertEquals(k, listOf("ps1", "ps1", null, null), got.map { it.optString("PlaySessionId").ifEmpty { null } })
            // The server's own pick when the app asked for none, in every report but the stop.
            assertEquals(k, listOf(2, 2, null, 2), got.map { if (it.has("AudioStreamIndex")) it.getInt("AudioStreamIndex") else null })
            assertEquals(k, listOf(4, 4, null, 4), got.map { if (it.has("SubtitleStreamIndex")) it.getInt("SubtitleStreamIndex") else null })
            assertEquals(k, listOf(null, false, null, true), got.map { if (it.has("IsPaused")) it.getBoolean("IsPaused") else null })
            assertEquals(k, listOf(null, "TimeUpdate", null, "Pause"), got.map { it.optString("EventName").ifEmpty { null } })
        }
    }

    @Test fun testPicksAreTheStreamsOwn() {
        for ((tracks, want) in listOf(TrackSelection("3", TrackSelection.Subtitle.track("5")) to listOf(3, 5), TrackSelection(subtitle = TrackSelection.Subtitle.off) to listOf(2, -1))) {
            val got = reports { jf ->
                jf.playbackSource(film, 0.0, "watch", tracks)
                jf.report(PlaybackReport.start, film, 61.5, "watch")
            }
            assertEquals(1, got.size)
            assertEquals(want, listOf(got[0].getInt("AudioStreamIndex"), got[0].getInt("SubtitleStreamIndex")))
        }
    }
}
