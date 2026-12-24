package com.rerunguide.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asExecutor
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONTokener
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicReference
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * What the servers' device lists call this client: X-Plex-Platform / X-Plex-Device, the MediaBrowser `Device`.
 * The app sets `device` at startup ("Google TV", "Fire TV", "Android phone", "Android tablet"). Plex transcodes send
 * "Generic" instead (PlexClient.transcodeSource says why).
 */
object ClientDevice {
    @Volatile var platform = "Android"
    @Volatile var device = "Android"
    /** What this device's decoders play (the app fills these from MediaCodecList at launch): the servers transcode
     *  everything else. Many phones have no AC-3/E-AC-3 decoder and Android before 12 none for ALAC. */
    @Volatile var videoCodecs = "h264,hevc"
    @Volatile var audioCodecs = "aac,ac3,eac3"
    /** Direct play may also carry lossless audio in mp4. */
    @Volatile var directPlayAudioCodecs = "aac,ac3,eac3,alac,flac"
    /** The screen shows HDR (Swift: AVPlayer.eligibleForHDRPlayback). Without it Plex tone-maps HDR sources. */
    @Volatile var hdr = true
    /** The app's version for X-Plex-Version and the MediaBrowser `Version`, so a server's device list shows the build
     *  that is really talking to it. The app sets it at startup; "1.0" until then and under the core tests. */
    @Volatile var version = "1.0"
}

/** Every backend (Plex, Emby, Jellyfin, demo) implements this. The guide and player only ever see this interface. */
interface MediaServer {
    val kind: ServerKind
    /** Human name shown in Settings ("Living Room", "Basement"). */
    val serverName: String get() = kind.displayName
    /** Libraries/sections the user can put on the air. */
    suspend fun libraries(): List<LibrarySection> = emptyList()
    /** Every movie and episode in `sections` (null = every library). Called at launch and on "Rebuild"; the app caches it. */
    suspend fun libraryItems(sections: List<LibrarySection>?): List<MediaItem>
    /**
     * The newest items in `sections` (null = every library) by date added: at most `limit` movies and `limit` episodes per
     * library, cheap enough to ask every time the app opens. Feeds the channels between full loads.
     */
    suspend fun recentlyAdded(sections: List<LibrarySection>?, limit: Int): List<MediaItem> = emptyList()
    /**
     * Stream URL for `item`, starting `startingAt` seconds in (the guide joins shows mid-stream).
     * `session` is a caller-chosen label ("preview", "watch") so a backend keeps one server-side stream per purpose.
     * Default `tracks` = server-default tracks (the guide preview, trailers).
     */
    suspend fun playbackSource(item: MediaItem, startingAt: Double, session: String, tracks: TrackSelection = TrackSelection()): PlaybackSource
    /** Audio and subtitle tracks of `item`, for the picker. Empty when the backend can't say. */
    suspend fun tracks(item: MediaItem): List<MediaTrack> = emptyList()
    /** A trailer for `item` (local extra or remote trailer the server can stream), or null when it has none. */
    suspend fun trailer(item: MediaItem, session: String): PlaybackSource? = null
    /** Best-effort release of the server-side stream for `session`; no-op for backends without one. */
    suspend fun stopPlayback(session: String) {}
    /** Marks `item` (an episode itself, not its show) watched for the signed-in user, as the server's own "mark as
     *  watched" does. No-op for the demo. */
    suspend fun markWatched(item: MediaItem) {}
    /** Tells the server where the viewer is in `item`, as its own apps do, so its Continue Watching keeps the place
     *  (`AppModel.reportTick`: a program started from its beginning). `session`: the stream's label, as in
     *  `playbackSource`. Best effort, given up after 5 s. No-op for the demo. */
    suspend fun report(event: PlaybackReport, item: MediaItem, position: Double, session: String) {}
    /** Absolute, authenticated URL for a server-relative artwork path, or null. */
    fun artworkURL(path: String?): String?
    /** Wide art for the preview window, falling back to the poster. */
    fun backdropURL(item: MediaItem): String? = artworkURL(item.backdropPath ?: item.artworkPath)
    /** The server's playlists or collections (`kind`; every other kind has none), for the New channel picker: each one's
     *  name, id and size. Where a server keeps collections by library, those of `sections` (null = every library). */
    suspend fun lists(kind: ChannelBuilder.CandidateKind, sections: List<LibrarySection>?): List<ChannelBuilder.Candidate> = emptyList()
    /** What a playlist or collection holds, in its order (`ChannelBuilder.listItems` finds it in the library). */
    suspend fun members(id: String, kind: ChannelBuilder.CandidateKind): List<ListMember> = emptyList()
}

/** A progress report (`MediaServer.report`): the program started, is at a place playing or paused, or was left. */
enum class PlaybackReport { start, playing, paused, stop }

/** One entry of a playlist or collection as the server lists it: a film or an episode, or a whole show (a Plex collection
 *  can hold shows). */
sealed interface ListMember {
    data class item(val item: MediaItem) : ListMember
    data class show(val id: String, val title: String) : ListMember
}

sealed class MediaServerError(val errorDescription: String) : Exception(errorDescription) {
    class unauthorized : MediaServerError("Not authorized. Sign in again.")
    class http(val code: Int, val body: String) : MediaServerError("Server returned $code")
    class invalidResponse(val why: String) : MediaServerError("Unexpected response: $why")
    class notFound(val what: String) : MediaServerError("Not found: $what")
    /** The server answered and said no (an account's limits, no stream for this device). The sentence is written for
     *  the viewer and is the whole message. */
    class refused(val why: String) : MediaServerError(why)
}

/**
 * One refused request (`MediaServerError.unauthorized`) is a question, not a verdict: a server can refuse a single trailer
 * or stream, and Plex refuses everything for a while when it can't reach plex.tv to look the token up. The app asks
 * (`AppModel.checkSignIn`), and `verdict` says what the answers come to.
 */
object SignInCheck {
    /** The server's answer when it is asked for its libraries, which it owes every sign-in it knows. `unclear`: none, or
     *  one that says nothing about the sign-in (busy, starting up). */
    enum class Answer { allowed, refused, unclear }
    /** plex.tv's answer when it is asked, with the account's token, for the token of a server that refused: it doesn't
     *  take the account's token, it no longer lists the server for the account, it hands out the same token again, or a
     *  new one, with the server's own answer to that. `unclear`: no answer, or no account token to ask with. */
    sealed interface PlexTV {
        data object refused : PlexTV
        data object gone : PlexTV
        data object same : PlexTV
        class new(val token: String, val answer: Answer) : PlexTV
        data object unclear : PlexTV
    }
    /** `unclear`: nothing changes, and the next refusal asks again. `renew`: go on with this token. */
    sealed interface Verdict {
        data object fine : Verdict
        data object unclear : Verdict
        data object askPlexTV : Verdict
        data class renew(val token: String) : Verdict
        data object signOut : Verdict
    }

    suspend fun ask(server: MediaServer): Answer = try {
        server.libraries(); Answer.allowed
    } catch (e: kotlinx.coroutines.CancellationException) {
        throw e
    } catch (e: MediaServerError.unauthorized) {
        Answer.refused
    } catch (e: Exception) {
        Answer.unclear
    }

    /** `plexTV`: null until it has been asked. The same token again is no reason to sign out: plex.tv stands by it, so the
     *  server is the one that can't tell, and signing in again would only bring that token back. */
    fun verdict(kind: ServerKind, server: Answer, plexTV: PlexTV? = null): Verdict = when (server) {
        Answer.allowed -> Verdict.fine
        Answer.unclear -> Verdict.unclear
        Answer.refused -> if (kind != ServerKind.plex) Verdict.signOut else when (plexTV) {
            null -> Verdict.askPlexTV
            PlexTV.refused, PlexTV.gone -> Verdict.signOut
            PlexTV.same, PlexTV.unclear -> Verdict.unclear
            is PlexTV.new -> when (plexTV.answer) {
                Answer.allowed -> Verdict.renew(plexTV.token)
                Answer.refused -> Verdict.signOut
                Answer.unclear -> Verdict.unclear
            }
        }
    }
}

/** `URLRequest`, as much of it as the clients use. */
class URLRequest(var url: String, var timeoutInterval: Double = 60.0) {
    /** A shorter wait for the connect alone; null: `timeoutInterval`, which covers it in URLRequest. */
    var connectTimeout: Double? = null
    var httpMethod = "GET"
    var httpBody: ByteArray? = null
    /** false: a 3xx is the answer (so it throws), for a question only the asked address may answer. Swift passes
     *  `redirects: false` to `HTTP.json`. */
    var followsRedirects = true
    val headers = LinkedHashMap<String, String>()
    fun setValue(value: String?, forHTTPHeaderField: String) {
        if (value == null) headers.remove(forHTTPHeaderField) else headers[forHTTPHeaderField] = value
    }
}

/** One ask of a sign-in poll, which goes on for minutes: a request that got no answer (a Wi-Fi blip, the network gone while
 *  the app was away) or that the server was too busy for is null, "not yet", so the code on screen stays good. Anything
 *  else the server said, an expired code included, is thrown. */
internal suspend fun <T> pollAnswer(ask: suspend () -> T?): T? = try {
    ask()
} catch (e: java.io.IOException) {
    null
} catch (e: MediaServerError.http) {
    if (e.code == 429 || e.code >= 500) null else throw e
}

/** Shows a sign-in code and asks every 3 s until it is approved. The viewer types it elsewhere, or off TV in this device's
 *  own browser: `poll` asks nothing while the app is away (null), and on the way back the asking goes on with the same
 *  code. A code the server no longer knows (`notFound`) is replaced by a fresh one (the viewer just reads the new code), at
 *  most ten of them. */
suspend fun <Code, Answer : Any> approvedCode(
    every: Long = 3000, request: suspend () -> Code, show: (Code) -> Unit, poll: suspend (Code) -> Answer?,
): Answer {
    repeat(10) {
        val code = request()
        show(code)
        try {
            while (true) {
                delay(every)
                poll(code)?.let { return it }
            }
        } catch (e: MediaServerError.notFound) { }   // expired
    }
    throw MediaServerError.refused("The code expired. Try again for a new one.")
}

/** Minimal shared HTTP helper. Throws `MediaServerError` on non-2xx. */
object HTTP {
    /** Blocking HttpURLConnection on Dispatchers.IO; cancelling the coroutine disconnects, like a URLSession task. */
    suspend fun data(request: URLRequest): ByteArray = suspendCancellableCoroutine { cont ->
        val conn = AtomicReference<HttpURLConnection?>(null)   // the hop in flight
        cont.invokeOnCancellation { runCatching { conn.get()?.disconnect() } }
        Dispatchers.IO.asExecutor().execute {
            try { cont.resume(perform(request, conn)) } catch (e: Throwable) { cont.resumeWithException(e) }
        }
    }

    /** URLSession follows redirects itself (http → https too, which HttpURLConnection won't): 301/302/303 turn a
     *  POST into a GET without its body, 307/308 keep the method and body. Never https → http: the token header would
     *  follow it in the clear, so that fails like any network error. */
    private fun perform(request: URLRequest, current: AtomicReference<HttpURLConnection?>): ByteArray {
        var url = URL(request.url)
        var method = request.httpMethod
        var body = request.httpBody
        repeat(16) {
            val conn = url.openConnection() as HttpURLConnection
            current.set(conn)
            conn.connectTimeout = ((request.connectTimeout ?: request.timeoutInterval) * 1000).toInt()
            conn.readTimeout = (request.timeoutInterval * 1000).toInt()
            conn.requestMethod = method
            conn.instanceFollowRedirects = false
            for ((k, v) in request.headers) conn.setRequestProperty(k, v)
            if (body != null || method == "POST" || method == "PUT") {
                conn.doOutput = true
                conn.setFixedLengthStreamingMode(body?.size ?: 0)
                conn.outputStream.use { if (body != null) it.write(body) }
            }
            // Reading the stream to the end (no disconnect) hands the socket back to the keep-alive pool.
            val code = conn.responseCode
            val location = conn.getHeaderField("Location")
            if (request.followsRedirects && code in setOf(301, 302, 303, 307, 308) && location != null) {
                runCatching { conn.inputStream.use { it.readBytes() } }
                val next = URL(url, location)
                if (url.protocol == "https" && next.protocol != "https") throw java.net.ProtocolException("insecure redirect")
                url = next
                if (code == 303 || (code != 307 && code != 308 && method == "POST")) { method = "GET"; body = null }
                return@repeat
            }
            // A 3xx that is not followed has its body on inputStream (errorStream starts at 400): read it too, or its socket is never handed back.
            val data = (if (code in 200 until 400) conn.inputStream else conn.errorStream)?.use { it.readBytes() } ?: ByteArray(0)
            if (code !in 200 until 300) {
                // 401 only: a 403 refuses a good token (a Jellyfin access schedule, remote access off, a proxy's block), and
                // `unauthorized` puts the sign-in in question (`SignInCheck`). Emby's parental controls refuse with a 401 of
                // their own, marked X-Application-Error-Code: ParentalControl.
                if (code == 401 && conn.getHeaderField("X-Application-Error-Code") != "ParentalControl") throw MediaServerError.unauthorized()
                throw MediaServerError.http(code, String(data, Charsets.UTF_8))
            }
            return data
        }
        throw java.net.ProtocolException("Too many redirects")
    }

    /**
     * The response parsed with org.json (JSONObject / JSONArray / Boolean / Number / String), handed to `decode`.
     * A parse failure or a decode failure (missing key, wrong type) is `invalidResponse`, as Swift's Decodable failures are.
     * Parsing runs off the main thread, like Swift's nonisolated async helpers.
     */
    suspend fun <T> json(request: URLRequest, decode: (Any) -> T): T = withContext(Dispatchers.Default) {
        val data = data(request)
        try {
            decode(JSONTokener(String(data, Charsets.UTF_8)).nextValue())
        } catch (e: Exception) {
            if (e is MediaServerError) throw e
            throw MediaServerError.invalidResponse(e.javaClass.simpleName)   // org.json's message can quote the body
        } catch (e: StackOverflowError) {   // Android's org.json recurses with no depth limit
            throw MediaServerError.invalidResponse("nested too deep")
        }
    }
}

/** Swift `try?` for suspend calls that must still honour cancellation. */
suspend fun <T> runCatchingNonCancel(block: suspend () -> T): T? =
    try { block() } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { null }

/** `URLComponents.queryItems` → "?a=1&b=2", every reserved character percent-encoded (servers decode either way). */
internal fun queryString(query: List<Pair<String, String>>): String =
    if (query.isEmpty()) "" else "?" + query.joinToString("&") { (k, v) -> "${percentEncode(k)}=${percentEncode(v)}" }

/** RFC 3986 unreserved characters stay; everything else is %XX of its UTF-8 bytes. */
internal fun percentEncode(s: String): String =
    java.net.URLEncoder.encode(s, "UTF-8").replace("+", "%20").replace("%7E", "~").replace("*", "%2A")
