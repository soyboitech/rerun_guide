package com.rerunguide.core

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test
import java.net.InetSocketAddress
import java.net.URI
import java.util.Collections

/**
 * A server's "no" to a stream reaches the viewer as one plain sentence (Plex's /decision codes, Emby and Jellyfin's
 * PlaybackInfo ErrorCode), and a Plex Relay link asks for a stream the relay can carry. The servers are one local
 * stand-in that answers `routes` (path → status and body) and records each request's Accept header.
 */
class RefusalTests {
    private val routes = Collections.synchronizedMap(HashMap<String, Pair<Int, String>>())
    private val accepts = Collections.synchronizedList(mutableListOf<String?>())
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        createContext("/") { ex ->
            accepts.add(ex.requestHeaders.getFirst("Accept"))
            val (code, body) = routes[ex.requestURI.path] ?: (404 to "")
            val b = body.toByteArray()
            ex.sendResponseHeaders(code, if (b.isEmpty()) -1 else b.size.toLong()); ex.responseBody.use { it.write(b) }
        }
        start()
    }
    private val base = "http://127.0.0.1:${server.address.port}"
    private val item = MediaItem(id = "7", kind = MediaItem.Kind.movie, title = "Night Shift", runtime = 5400.0)

    @After fun stop() { server.stop(0) }

    @Test fun testPlexDecisionCodes() {
        assertEquals("This Plex server won’t stream to this account away from home.", PlexClient.refusal(general = 2013, transcode = null))
        assertEquals("The server can’t play or convert this program for this device.", PlexClient.refusal(general = 2000, transcode = null))
        assertEquals("The server can’t play or convert this program for this device.", PlexClient.refusal(general = 1001, transcode = 4005))
        // Anything else goes ahead to start.m3u8: direct play or conversion OK, another trouble, no decision read.
        assertNull(PlexClient.refusal(general = 1000, transcode = 1000))
        assertNull(PlexClient.refusal(general = 1001, transcode = 1001))
        assertNull(PlexClient.refusal(general = 2001, transcode = null))
        assertNull(PlexClient.refusal(general = null, transcode = null))
    }

    @Test fun testEmbyAndJellyfinErrorCodes() {
        assertEquals("The server doesn’t let this account play this program.", JellyfinClient.refusal("NotAllowed"))
        assertEquals("The server is at its stream limit. Try again in a moment.", JellyfinClient.refusal("RateLimitExceeded"))
        assertEquals("The server has no stream this device can play.", JellyfinClient.refusal("NoCompatibleStream"))
        assertNull(JellyfinClient.refusal(null))
        assertNull(JellyfinClient.refusal("SomethingNew"))
    }

    /** The load ends with the sentence alone, its whole error text, an error status or not; a decision that refuses
     *  nothing still plays. */
    @Test fun testPlexLoadStopsAtARefusal() = runBlocking {
        val plex = PlexClient(base, "t", "test")
        val decision = "/video/:/transcode/universal/decision"
        routes[decision] = 200 to """{"MediaContainer":{"generalDecisionCode":2013,"generalDecisionText":"No."}}"""
        try { plex.playbackSource(item, 0.0, "watch"); fail("played") }
        catch (e: MediaServerError.refused) { assertEquals("This Plex server won’t stream to this account away from home.", e.localizedMessage) }
        assertEquals("application/json", accepts.last())
        routes[decision] = 400 to """{"MediaContainer":{"generalDecisionCode":1001,"transcodeDecisionCode":4005}}"""
        try { plex.playbackSource(item, 0.0, "watch"); fail("played") }
        catch (e: MediaServerError.refused) { assertEquals("The server can’t play or convert this program for this device.", e.localizedMessage) }
        routes[decision] = 200 to """{"MediaContainer":{"generalDecisionCode":1001}}"""
        val src = plex.playbackSource(item, 0.0, "watch")
        assertEquals("/video/:/transcode/universal/start.m3u8", URI(src.url).path)
    }

    @Test fun testJellyfinLoadStopsAtARefusal() = runBlocking {
        val jf = JellyfinClient(base, "t", "u", "d", ServerKind.jellyfin)
        routes["/Items/7/PlaybackInfo"] = 200 to """{"ErrorCode":"RateLimitExceeded"}"""   // no MediaSources: it still decodes
        try { jf.playbackSource(item, 0.0, "watch"); fail("played") }
        catch (e: MediaServerError.refused) { assertEquals("The server is at its stream limit. Try again in a moment.", e.localizedMessage) }
    }

    /** A refused request (401) and what it comes to, for every combination of answers (`SignInCheck`): only a sign-in that
     *  is really dead signs the device out. */
    @Test fun testRefusedSignIn() {
        val allowed = SignInCheck.Answer.allowed; val refused = SignInCheck.Answer.refused; val unclear = SignInCheck.Answer.unclear
        for (kind in listOf(ServerKind.plex, ServerKind.jellyfin, ServerKind.emby)) {
            assertEquals(SignInCheck.Verdict.fine, SignInCheck.verdict(kind, allowed))
            assertEquals(SignInCheck.Verdict.unclear, SignInCheck.verdict(kind, unclear))
            assertEquals(if (kind == ServerKind.plex) SignInCheck.Verdict.askPlexTV else SignInCheck.Verdict.signOut, SignInCheck.verdict(kind, refused))
        }
        for ((says, want) in listOf(
            SignInCheck.PlexTV.refused to SignInCheck.Verdict.signOut, SignInCheck.PlexTV.gone to SignInCheck.Verdict.signOut,
            SignInCheck.PlexTV.same to SignInCheck.Verdict.unclear, SignInCheck.PlexTV.unclear to SignInCheck.Verdict.unclear,
            SignInCheck.PlexTV.new("t2", allowed) to SignInCheck.Verdict.renew("t2"),
            SignInCheck.PlexTV.new("t2", refused) to SignInCheck.Verdict.signOut, SignInCheck.PlexTV.new("t2", unclear) to SignInCheck.Verdict.unclear,
        )) assertEquals("$says", want, SignInCheck.verdict(ServerKind.plex, refused, says))
    }

    /** Plex Relay: at most 1.5 Mbps at 480p whatever Settings says, the preview included. Off the relay, as before. */
    @Test fun testRelayCapsTheStream() {
        fun cap(kbps: Int, session: String = "watch", relay: Boolean) =
            PlexClient.capQuery(kbps, session, relay).joinToString("&") { (k, v) -> "$k=$v" }
        assertEquals("maxVideoBitrate=1500&videoResolution=720x480", cap(0, relay = true))
        assertEquals("maxVideoBitrate=1500&videoResolution=720x480", cap(20000, relay = true))
        assertEquals("maxVideoBitrate=1500&videoResolution=720x480", cap(0, "preview", relay = true))
        assertEquals("", cap(0, relay = false))
        assertEquals("maxVideoBitrate=8000&videoResolution=1920x1080", cap(8000, relay = false))
        assertEquals("maxVideoBitrate=2000&videoResolution=1280x720", cap(2000, relay = false))
        assertEquals("maxVideoBitrate=4000&videoResolution=1280x720", cap(0, "preview", relay = false))
    }
}
