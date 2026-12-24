package com.rerunguide.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.time.Instant
import java.util.concurrent.ConcurrentHashMap

private const val SERIES_FIELDS = "Genres,People,OfficialRating"
private val FETCHES = listOf("Movie" to "Genres,People,Overview,ProductionYear,OfficialRating,DateCreated,Path,CommunityRating",
                             "Episode" to "Overview,SeriesPrimaryImage,ProductionYear,OfficialRating,DateCreated")

/** Emby and Jellyfin share one client; `kind` selects the few places they differ. */
class JellyfinClient(
    baseURL: String,
    val token: String,
    val userID: String,
    val deviceID: String,
    override val kind: ServerKind,
    serverName: String = "",
    /** Streaming cap in kbit/s, 0 = original. Sent as MaxStreamingBitrate in PlaybackInfo and its DeviceProfile. */
    val maxBitrateKbps: Int = 0,
) : MediaServer {
    val baseURL: String = if (baseURL.endsWith("/")) baseURL.dropLast(1) else baseURL
    override val serverName: String =
        serverName.ifEmpty { runCatching { java.net.URL(baseURL).host.removeSurrounding("[", "]") }.getOrNull()?.takeIf { it.isNotEmpty() } ?: kind.displayName }

    /** `session` label → PlaySessionId of the transcode last started for it, so the next load (or stopPlayback) can kill it. */
    private val sessions = ConcurrentHashMap<String, String>()
    /**
     * MediaSources[0].Id per item, filled by `tracks(item)` and by each stream made. Emby (verified on 4.10) only honours
     * AudioStreamIndex / SubtitleStreamIndex when the PlaybackInfo query also names the MediaSourceId; Jellyfin doesn't
     * mind it. Progress reports name it too.
     */
    private val sourceIDs = ConcurrentHashMap<String, String>()
    /** The audio and subtitle stream indices that play, per item, for its progress reports: those the stream was asked
     *  with, else the source's defaults for this account (subtitle -1: none). Kept apart from `sessions`, which a
     *  reload or Home clears while the reports go on. */
    private val played = ConcurrentHashMap<String, Played>()
    private class Played(val audio: Int?, val subtitle: Int)

    init {
        require(kind == ServerKind.emby || kind == ServerKind.jellyfin)
    }

    // MARK: - Sign-in

    private class Auth(val AccessToken: String, val UserId: String)
    private fun auth(o: Any) = (o as JSONObject).let { Auth(it.getString("AccessToken"), it.getJSONObject("User").getString("Id")) }

    /** Jellyfin Quick Connect (Jellyfin only): show `code`, user approves it in Settings › Quick Connect, poll, then exchange.
     *  Every call is unauthenticated but carries the MediaBrowser header so the server records the device.
     *  `baseURL`: where the code was made (`secureBase`), and so where to ask about it and sign in with it. */
    data class QuickConnectSession(val code: String, val secret: String, val baseURL: String)

    companion object {
        /** The viewer's sentence for PlaybackInfo's ErrorCode (the same three on both servers), or null to go on. It comes
         *  with no MediaSources, so without it the viewer would only hear that the answer was unexpected. */
        internal fun refusal(code: String?): String? = when (code) {
            "NotAllowed" -> "The server doesn’t let this account play this program."
            "RateLimitExceeded" -> "The server is at its stream limit. Try again in a moment."
            "NoCompatibleStream" -> "The server has no stream this device can play."
            else -> null
        }

        /**
         * Emby (verified on 4.10) restarts the encoder of an fMP4 HLS stream mid-play with segments whose tfdt starts over at 0
         * and no EXT-X-DISCONTINUITY; ExoPlayer (and AVPlayer) freeze on the jump back, burn-in or remux alike. Its TS segments
         * keep the source timestamps across restarts, and ExoPlayer plays HEVC in TS, so VideoCodec stays as asked (the Swift
         * client switches fewer streams to TS and limits every TS one to H.264: AVPlayer has no HEVC in TS). A WebVTT rendition goes
         * TS on Jellyfin too: both servers stamp every subtitle segment X-TIMESTAMP-MAP=MPEGTS:900000 (Emby 4.10 ignores
         * VttTimestampMap; Jellyfin releases before PR #17299), which matches TS video (PTS from 10 s) and puts cues 10 s late
         * over fMP4 (tfdt from 0). ponytail: a Jellyfin HEVC source keeps fMP4 and late cues, as in the Swift client; extend
         * once it's checked on a Jellyfin server.
         * Only a selected subtitle the server lists as an HLS rendition (SubtitleMethod=Hls) is in the playlist; a burn-in
         * (Encode) is in the picture. Returns the rewritten TranscodingUrl path and whether the pick is a playlist rendition.
         */
        fun segments(path: String, kind: ServerKind, picked: Boolean, hevc: Boolean): Pair<String, Boolean> {
            val hlsSubs = picked && path.contains("SubtitleMethod=Hls")
            val ts = kind == ServerKind.emby || (hlsSubs && !hevc)
            return (if (ts) path.replace("SegmentContainer=mp4", "SegmentContainer=ts") else path) to hlsSubs
        }

        /** Username/password sign-in. Returns a ready client; persist its `baseURL` (https when that answered, see
         *  `secureBase`), `token` and `userID`. */
        suspend fun login(baseURL: String, username: String, password: String, deviceID: String, kind: ServerKind): JellyfinClient {
            val anon = JellyfinClient(baseURL = secureBase(baseURL, deviceID), token = "", userID = "", deviceID = deviceID, kind = kind)
            val body = JSONObject().put("Username", username).put("Pw", password).toString().toByteArray(Charsets.UTF_8)
            return anon.signedIn(HTTP.json(anon.request("/Users/AuthenticateByName", method = "POST", body = body), anon::auth))
        }

        /**
         * Where a sign-in goes: `baseURL` with https in place of http when a server answers there (port 443 when no port
         * was typed, the typed port otherwise), else `baseURL` as given. A typed address with no scheme is taken as http
         * (`AppModel.normalized`), and the password or the Quick Connect secret must not cross in the clear, or be lost
         * to a proxy's redirect (a 405), when the server has TLS. The question is /System/Info/Public, asked without a
         * token and without following redirects: only the asked address may answer.
         * ponytail: that address only (an http side that redirects to another name or path is not followed), and asked on
         * every attempt: remember the answer if a port that swallows the question (a firewall that drops 443; a server's
         * plain port refuses a TLS hello at once) makes each try wait out the timeout (2 seconds an address here, 4 at most).
         * Only at sign-in: a link saved earlier keeps its scheme until the viewer signs out and in, and the addresses an
         * Emby Connect account lists are used as listed. An http:// typed on purpose is asked too; typing the port
         * (host:80) stays on http.
         */
        internal suspend fun secureBase(baseURL: String, deviceID: String): String {
            if (!baseURL.startsWith("http://", ignoreCase = true)) return baseURL
            val https = "https://" + baseURL.substring(7)
            return if (answers(https, deviceID)) https else baseURL
        }

        /** `secureBase`'s question: whether a server itself answers at `base`, within 4 seconds. */
        private suspend fun answers(base: String, deviceID: String): Boolean {
            val probe = anonymous(base, deviceID).request("/System/Info/Public")
            // Android's HttpURLConnection tries every address a name resolves to in turn, each with the full
            // connect timeout (the JDK's tries one): 2 seconds apiece, so a silent first address (a dead IPv6 route)
            // still leaves time for the next, and 4 for the whole question.
            probe.connectTimeout = 2.0; probe.timeoutInterval = 4.0
            probe.followsRedirects = false
            // `is String`: Android's getString would read a number or an object as text.
            return withTimeoutOrNull(4_000) { runCatchingNonCancel { HTTP.json(probe) { (it as JSONObject).opt("Id") is String } } } == true
        }

        /**
         * The servers a typed or pasted address can mean, best first. A page's address is cut down to its server: no query,
         * no fragment, nothing from /web (the web client) on. Any other path stays, a proxy's prefix. A typed port is the
         * only one tried, over https before http; without one, https on 443 and 8920 come before http on 8096 and 80. A
         * typed https:// is never tried over http; a typed http:// is still tried over https first (`secureBase`).
         */
        fun addresses(typed: String): List<String> {
            var s = typed.trim().takeWhile { it != '?' && it != '#' }
            if (!s.contains("://")) s = "http://$s"
            val u = runCatching { java.net.URL(s) }.getOrNull()?.takeIf { it.host.isNotEmpty() } ?: return emptyList()
            val host = (u.userInfo?.let { "$it@" } ?: "") + u.host
            val path = u.path.split("/").filter { it.isNotEmpty() }.takeWhile { !it.equals("web", ignoreCase = true) }.joinToString("") { "/$it" }
            val ways = if (u.port != -1) listOf("https" to ":${u.port}", "http" to ":${u.port}")
                else listOf("https" to "", "https" to ":8920", "http" to ":8096", "http" to "")
            return ways.filter { u.protocol != "https" || it.first == "https" }.map { (scheme, port) -> "$scheme://$host$port$path" }
        }

        /** The best of `addresses` (they come best first) that a server answers at, or null. All are asked at the same time;
         *  a better one is waited for, a worse one never. */
        suspend fun answering(addresses: List<String>, deviceID: String): String? = coroutineScope {
            val asks = addresses.map { it to async { answers(it, deviceID) } }
            val best = asks.firstOrNull { (_, ask) -> ask.await() }?.first
            asks.forEach { (_, ask) -> ask.cancel() }
            best
        }

        suspend fun quickConnectStart(baseURL: String, deviceID: String): QuickConnectSession {
            val anon = anonymous(secureBase(baseURL, deviceID), deviceID)
            if (!HTTP.json(anon.request("/QuickConnect/Enabled")) { it as Boolean }) throw MediaServerError.notFound("Quick Connect")
            val start = { o: Any -> (o as JSONObject).let { QuickConnectSession(code = it.getString("Code"), secret = it.getString("Secret"), baseURL = anon.baseURL) } }
            return try {
                HTTP.json(anon.request("/QuickConnect/Initiate", method = "POST"), start)
            } catch (e: MediaServerError.http) {
                if (e.code != 405) throw e
                HTTP.json(anon.request("/QuickConnect/Initiate"), start)   // 10.8 only routes GET
            }
        }

        /** Whether the server says Quick Connect is switched off. No answer is a no: the Quick Connect page then asks for
         *  itself, and says what went wrong. */
        suspend fun quickConnectIsOff(baseURL: String, deviceID: String): Boolean {
            val r = anonymous(baseURL, deviceID).request("/QuickConnect/Enabled")
            r.timeoutInterval = 4.0
            return runCatchingNonCancel { HTTP.json(r) { it as Boolean } } == false
        }

        /** true once the user has approved the code. Throws `notFound` when the code has expired. */
        suspend fun quickConnectIsApproved(baseURL: String, secret: String, deviceID: String): Boolean {
            val anon = anonymous(baseURL, deviceID)
            return try {
                pollAnswer { HTTP.json(anon.request("/QuickConnect/Connect", query = mapOf("secret" to secret))) { (it as JSONObject).getBoolean("Authenticated") } } ?: false
            } catch (e: MediaServerError.http) {
                if (e.code == 404) throw MediaServerError.notFound("Quick Connect code (expired)") else throw e
            }
        }

        suspend fun loginWithQuickConnect(baseURL: String, secret: String, deviceID: String): JellyfinClient {
            val anon = anonymous(baseURL, deviceID)
            val body = JSONObject().put("Secret", secret).toString().toByteArray(Charsets.UTF_8)
            return anon.signedIn(HTTP.json(anon.request("/Users/AuthenticateWithQuickConnect", method = "POST", body = body), anon::auth))
        }

        /**
         * Emby Connect (Emby only): trade a server's Connect access key (`EmbyConnect.servers`) for a local sign-in, trying its
         * addresses in order, LAN first, with short timeouts so a viewer away from home doesn't sit on the LAN one.
         * A LAN address gets the key only if its /System/Info/Public, asked without a token, names this server.
         */
        suspend fun connectExchange(server: PlexServer, connectUserID: String, deviceID: String): JellyfinClient {
            var last: Exception = MediaServerError.notFound("an address for ${server.name}")
            var answered: Exception? = null   // a server's own refusal says more than another address timing out
            for (a in server.addresses.ifEmpty { listOf(PlexAddress(server.baseURL, local = false)) }) {
                if (a.local) {
                    val probe = JellyfinClient(a.url, token = "", userID = "", deviceID = deviceID, kind = ServerKind.emby).request("/System/Info/Public")
                    probe.timeoutInterval = 4.0
                    if (runCatchingNonCancel { HTTP.json(probe) { (it as JSONObject).stringOrNull("Id") } } != server.id) continue
                }
                val keyed = JellyfinClient(baseURL = a.url, token = server.accessToken, userID = "", deviceID = deviceID, kind = ServerKind.emby, serverName = server.name)
                val r = keyed.request("/Connect/Exchange", query = mapOf("format" to "json", "ConnectUserId" to connectUserID))
                r.timeoutInterval = if (a.local) 4.0 else 10.0
                try {
                    val (user, token) = HTTP.json(r) { (it as JSONObject).let { o -> o.getString("LocalUserId") to o.getString("AccessToken") } }
                    return JellyfinClient(baseURL = a.url, token = token, userID = user, deviceID = deviceID, kind = ServerKind.emby, serverName = server.name)
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: MediaServerError) {
                    answered = answered ?: e
                } catch (e: Exception) { last = e }
            }
            throw answered ?: last
        }

        private fun anonymous(baseURL: String, deviceID: String) =
            JellyfinClient(baseURL = baseURL, token = "", userID = "", deviceID = deviceID, kind = ServerKind.jellyfin)

        /**
         * Phone/TV-player-shaped profile: mp4/mov direct play only (no mkv); everything else becomes HLS, fMP4 first (HEVC is
         * only legal in fMP4 per Apple HLS spec 1.5), ts h264-only as the fallback for servers without fMP4 HLS.
         * The HLS playlist is full-length VOD starting at 0 (StartTimeTicks is ignored for hls); the player seeks to the offset.
         * Text subtitles (subrip/srt, mov_text, vtt, external .srt) ride along as WebVTT HLS renditions, so a sub track doesn't
         * force a burn-in transcode: Jellyfin picks that from the vtt/Hls SubtitleProfile alone; Emby (verified on 4.10) also
         * needs "ManifestSubtitles":"vtt" on the HLS TranscodingProfiles (Jellyfin ignores the unknown field), and without the
         * SubtitleProfile it burns in. ponytail: on Emby ASS and PGS/VobSub still burn in (full encode; ASS is never offered as
         * a rendition), and an mp4 with a selected sub goes HLS instead of direct play.
         */
        private fun deviceProfile(maxBitrate: Int): String = """
            {"MaxStreamingBitrate":$maxBitrate,
             "DirectPlayProfiles":[{"Type":"Video","Container":"mp4,m4v,mov","VideoCodec":"${ClientDevice.videoCodecs}","AudioCodec":"${ClientDevice.directPlayAudioCodecs}"}],
             "TranscodingProfiles":[
               {"Type":"Video","Container":"mp4","Protocol":"hls","VideoCodec":"${ClientDevice.videoCodecs}","AudioCodec":"${ClientDevice.audioCodecs}",
                "Context":"Streaming","MinSegments":2,"BreakOnNonKeyFrames":true,"MaxAudioChannels":"6","ManifestSubtitles":"vtt"},
               {"Type":"Video","Container":"ts","Protocol":"hls","VideoCodec":"h264","AudioCodec":"${ClientDevice.audioCodecs}",
                "Context":"Streaming","MinSegments":2,"BreakOnNonKeyFrames":true,"MaxAudioChannels":"6","ManifestSubtitles":"vtt"}],
             "CodecProfiles":[],"SubtitleProfiles":[{"Format":"vtt","Method":"Hls"}]}
            """.trimIndent()
    }

    /** Auth result → ready client, named after the server when it will say (best-effort; host otherwise). */
    private suspend fun signedIn(auth: Auth): JellyfinClient {
        val name = runCatchingNonCancel { HTTP.json(request("/System/Info/Public")) { (it as JSONObject).stringOrNull("ServerName") } } ?: ""
        return JellyfinClient(baseURL = baseURL, token = auth.AccessToken, userID = auth.UserId, deviceID = deviceID, kind = kind, serverName = name)
    }

    // MARK: - Library

    /** Wire shape of a BaseItemDto; property names mirror the JSON. */
    private class Item(o: JSONObject) {
        val Id: String = o.getString("Id")
        val Name: String? = o.stringOrNull("Name")
        val Type: String = o.getString("Type")
        val SeriesName: String? = o.stringOrNull("SeriesName")
        val SeriesId: String? = o.stringOrNull("SeriesId")
        val ParentIndexNumber: Int? = o.intOrNull("ParentIndexNumber")
        val IndexNumber: Int? = o.intOrNull("IndexNumber")
        val ProductionYear: Int? = o.intOrNull("ProductionYear")
        val RunTimeTicks: Long? = o.longOrNull("RunTimeTicks")
        val Genres: List<String>? = o.arrayOrNull("Genres")?.let { o.strings("Genres") }
        val ImageTags: JSONObject? = o.objectOrNull("ImageTags")
        val SeriesPrimaryImageTag: String? = o.stringOrNull("SeriesPrimaryImageTag")
        val BackdropImageTags: List<String>? = o.arrayOrNull("BackdropImageTags")?.let { o.strings("BackdropImageTags") }
        val ParentBackdropImageTags: List<String>? = o.arrayOrNull("ParentBackdropImageTags")?.let { o.strings("ParentBackdropImageTags") }
        val ParentBackdropItemId: String? = o.stringOrNull("ParentBackdropItemId")
        val Overview: String? = o.stringOrNull("Overview")
        val OfficialRating: String? = o.stringOrNull("OfficialRating")
        /** (Name, Type) pairs. */
        val People: List<Pair<String?, String?>>? = o.objectsOrNull("People")?.map { it.stringOrNull("Name") to it.stringOrNull("Type") }
        val DateCreated: String? = o.stringOrNull("DateCreated")
        /** The file, for a film's cut ({edition-…}); movies only. */
        val Path: String? = o.stringOrNull("Path")
        /** UserData.Played, this user's state. Both servers send it on /Users/{id}/Items unless EnableUserData=false (verified on Emby 4.10). */
        val Played: Boolean? = o.objectOrNull("UserData")?.boolOrNull("Played")
        val IsFavorite: Boolean? = o.objectOrNull("UserData")?.boolOrNull("IsFavorite")
        /** 0 to 10, films. Emby sends it only when Fields asks for it. */
        val CommunityRating: Double? = o.lenientDouble("CommunityRating")
        /** A playlist's or collection's size (Jellyfin sends it only when Fields asks for it), and a playlist's "Video" or "Audio". */
        val ChildCount: Int? = o.intOrNull("ChildCount")
        val MediaType: String? = o.stringOrNull("MediaType")
        /** Emby writes 7 fractional digits ("2026-02-12T08:00:00.0000000Z"); keep the whole seconds, as the Swift client does. */
        val added: Instant? get() = DateCreated?.let { runCatching { Instant.parse(it.take(19) + "Z") }.getOrNull() }

        val hasBackdrop: Boolean get() = !(BackdropImageTags ?: emptyList()).isEmpty()
        fun people(type: String): List<String> = (People ?: emptyList()).filter { it.second == type }.mapNotNull { it.first }
    }
    private class Page(val Items: List<Item>, val TotalRecordCount: Int)
    private fun page(o: Any) = (o as JSONObject).let { Page(it.getJSONArray("Items").objects().map(::Item), it.getInt("TotalRecordCount")) }

    override suspend fun libraries(): List<LibrarySection> {
        class View(val Id: String, val Name: String?, val CollectionType: String?)
        val views = HTTP.json(request("/Users/$userID/Views")) { o ->
            (o as JSONObject).getJSONArray("Items").objects().map { View(it.getString("Id"), it.stringOrNull("Name"), it.stringOrNull("CollectionType")) }
        }
        // Counts are a nicety: one request per view, in parallel, null when a view won't count.
        val counts = coroutineScope {
            views.map { v -> async { runCatchingNonCancel { count(v.Id) } } }.awaitAll()
        }
        return views.zip(counts).map { (v, n) ->
            val kind = when (v.CollectionType) { "movies" -> LibrarySection.Kind.movies; "tvshows" -> LibrarySection.Kind.shows; else -> LibrarySection.Kind.other }
            LibrarySection(id = v.Id, title = v.Name ?: "", kind = kind, itemCount = n)
        }
    }

    private suspend fun count(viewID: String): Int =
        HTTP.json(request("/Users/$userID/Items", query = mapOf(
            "ParentId" to viewID, "Recursive" to "true", "IncludeItemTypes" to "Movie,Series", "IsMissing" to "false", "Limit" to "1")), ::page).TotalRecordCount

    override suspend fun libraryItems(sections: List<LibrarySection>?): List<MediaItem> = withContext(Dispatchers.Default) {   // mapping off main, as in Swift
        // Episodes usually carry no Genres/People/rating of their own; inherit from the series. Episodes are also not asked
        // for Genres/People: a 10k-episode library's per-episode cast list is tens of MB of JSON on every library load.
        val series = LinkedHashMap<String, Item>()
        for (s in items(types = "Series", fields = SERIES_FIELDS)) series.putIfAbsent(s.Id, s)
        val out = mutableListOf<MediaItem>()
        for (parent in sections?.map { it.id } ?: listOf(null)) { // ponytail: sections fetched one after another; parallel if many large views make launch slow
            for ((types, fields) in FETCHES) {
                out += items(types = types, fields = fields, parent = parent).mapNotNull { mediaItem(it, series, parent) }
            }
        }
        out
    }

    /**
     * The newest `limit` movies and `limit` episodes of each library, by date added, plus their series: a few small requests,
     * so the app can run it every time it opens.
     */
    override suspend fun recentlyAdded(sections: List<LibrarySection>?, limit: Int): List<MediaItem> = withContext(Dispatchers.Default) {
        val found = mutableListOf<Pair<Item, String?>>()
        for (parent in sections?.map { it.id } ?: listOf(null)) {
            for ((types, fields) in FETCHES) {
                found += items(types = types, fields = fields, parent = parent, newest = limit).map { it to parent }
            }
        }
        val ids = found.mapNotNull { it.first.SeriesId }.toSortedSet().toList()
        val series = LinkedHashMap<String, Item>()
        if (ids.isNotEmpty()) for (s in items(types = "Series", fields = SERIES_FIELDS, ids = ids)) series.putIfAbsent(s.Id, s)
        found.mapNotNull { (i, parent) -> mediaItem(i, series, parent) }
    }

    private fun mediaItem(i: Item, series: Map<String, Item>, parent: String?): MediaItem? {
        fun <C : Collection<*>> or(a: C?, b: C?): C? = if (a?.isEmpty() == false) a else b
        fun or(a: String?, b: String?): String? = if (a?.isEmpty() == false) a else b
        fun backdrop(id: String) = "/Items/$id/Images/Backdrop/0"
        val ticks = i.RunTimeTicks
        if (ticks == null || ticks <= 0) return null
        val isEpisode = i.Type == "Episode"
        val show = if (isEpisode) i.SeriesId?.let { series[it] } else null
        val own = if (i.ImageTags?.has("Primary") == true) "/Items/${i.Id}/Images/Primary" else null
        val art = if (isEpisode && i.SeriesPrimaryImageTag != null && i.SeriesId != null) "/Items/${i.SeriesId}/Images/Primary" else own
        val parentBackdrop = i.ParentBackdropItemId ?: i.SeriesId
        val wide: String? = if (i.hasBackdrop) backdrop(i.Id)
            else if (!(i.ParentBackdropImageTags ?: emptyList()).isEmpty() && parentBackdrop != null) backdrop(parentBackdrop)
            else if (show != null && show.hasBackdrop) backdrop(show.Id)
            else null
        return MediaItem(id = i.Id, kind = if (isEpisode) MediaItem.Kind.episode else MediaItem.Kind.movie,
                         title = if (isEpisode) i.Name ?: "" else MediaItem.title(i.Name ?: "", MediaItem.edition(i.Path)),
                         seriesTitle = i.SeriesName, seriesID = i.SeriesId, season = i.ParentIndexNumber, episode = i.IndexNumber,
                         year = i.ProductionYear, genres = or(show?.Genres, i.Genres) ?: emptyList(),
                         runtime = ticks.toDouble() / 10_000_000, artworkPath = art, backdropPath = wide,
                         overview = or(i.Overview, null), contentRating = or(i.OfficialRating, show?.OfficialRating),
                         directors = or(i.people("Director"), show?.people("Director")) ?: emptyList(),
                         actors = (or(i.people("Actor"), show?.people("Actor")) ?: emptyList()).take(6),
                         libraryID = parent, addedAt = i.added, watched = i.Played == true,
                         rating = if (isEpisode) null else i.CommunityRating, favorite = i.IsFavorite == true || show?.IsFavorite == true)
    }

    /** Playlists, or collections ("BoxSet"): a music playlist is no channel. These servers keep collections apart from
     *  the libraries, so `sections` plays no part. */
    override suspend fun lists(kind: ChannelBuilder.CandidateKind, sections: List<LibrarySection>?): List<ChannelBuilder.Candidate> {
        if (!kind.fromServer) return emptyList()
        return items(types = if (kind == ChannelBuilder.CandidateKind.playlist) "Playlist" else "BoxSet", fields = "ChildCount")
            .filter { it.MediaType != "Audio" }.map { ChannelBuilder.Candidate(name = it.Name ?: "Untitled", id = it.Id, count = it.ChildCount ?: 0) }
    }

    /** In the list's own order: a query of its own, since `items` sorts by name. Only what `listItems` matches on is asked
     *  for: Emby leaves the year out unless asked, and a film's cut is read from its path. */
    override suspend fun members(id: String, kind: ChannelBuilder.CandidateKind): List<ListMember> {
        val all = mutableListOf<Item>()
        while (true) {
            val query = mutableMapOf("Fields" to "ProductionYear,Path", "StartIndex" to "${all.size}", "Limit" to "500")
            if (kind == ChannelBuilder.CandidateKind.playlist) query["UserId"] = userID else query["ParentId"] = id
            val page = HTTP.json(request(if (kind == ChannelBuilder.CandidateKind.playlist) "/Playlists/$id/Items" else "/Users/$userID/Items", query = query), ::page)
            all += page.Items
            if (page.Items.isEmpty() || all.size >= page.TotalRecordCount) break
        }
        return all.mapNotNull { i ->
            when (i.Type) {
                "Series" -> ListMember.show(i.Id, i.Name ?: "")
                "Movie", "Episode" -> mediaItem(i, emptyMap(), null)?.let { ListMember.item(it) }
                else -> null
            }
        }
    }

    /**
     * Pages through /Users/{id}/Items, optionally under one view. Jellyfin always sends OfficialRating/ProductionYear;
     * Emby (verified on 4.10) omits them unless they are listed in Fields, and both ignore Fields values they don't know.
     * `newest`: one page of that many, newest first by date added. `ids`: only those items.
     */
    private suspend fun items(types: String, fields: String, parent: String? = null, newest: Int? = null, ids: List<String>? = null): List<Item> {
        val all = mutableListOf<Item>()
        while (true) {
            val query = mutableMapOf("Recursive" to "true", "IncludeItemTypes" to types, "IsMissing" to "false", "SortBy" to "SortName",
                                     "Fields" to fields, "StartIndex" to "${all.size}", "Limit" to "500")
            if (parent != null) query["ParentId"] = parent
            if (newest != null) { query["SortBy"] = "DateCreated"; query["SortOrder"] = "Descending"; query["Limit"] = "$newest" }
            if (ids != null) query["Ids"] = ids.joinToString(",")
            val page = HTTP.json(request("/Users/$userID/Items", query = query), ::page)
            all += page.Items
            if (newest != null || page.Items.isEmpty() || all.size >= page.TotalRecordCount) return all
        }
    }

    // MARK: - Playback

    override suspend fun playbackSource(item: MediaItem, startingAt: Double, session: String, tracks: TrackSelection): PlaybackSource =
        playbackSource(itemID = item.id, startingAt = startingAt, session = session, tracks = tracks)

    private class Stream(o: JSONObject) {
        val Index: Int = o.getInt("Index")
        val Type: String = o.getString("Type")
        val Codec: String? = o.stringOrNull("Codec")
        val Language: String? = o.stringOrNull("Language")
        val Title: String? = o.stringOrNull("Title")
        val DisplayTitle: String? = o.stringOrNull("DisplayTitle")
        val DisplayLanguage: String? = o.stringOrNull("DisplayLanguage")
        val IsDefault: Boolean? = o.boolOrNull("IsDefault")
        val IsForced: Boolean? = o.boolOrNull("IsForced")
        val IsHearingImpaired: Boolean? = o.boolOrNull("IsHearingImpaired")
    }
    /** `DefaultAudioStreamIndex`: the audio the server plays for this account (its own pick, or the account's choice). */
    private class StreamSource(val Id: String?, val MediaStreams: List<Stream>?, val DefaultAudioStreamIndex: Int?)

    /** Audio/subtitle streams of the item's first MediaSource (same DTO on Emby and Jellyfin); id = the stream Index. */
    override suspend fun tracks(item: MediaItem): List<MediaTrack> {
        val sources = HTTP.json(request("/Users/$userID/Items/${item.id}", query = mapOf("Fields" to "MediaStreams"))) { o ->
            (o as JSONObject).objectsOrNull("MediaSources")?.map {
                StreamSource(it.stringOrNull("Id"), it.objectsOrNull("MediaStreams")?.map(::Stream), it.intOrNull("DefaultAudioStreamIndex"))
            }
        }
        sources?.firstOrNull()?.Id?.let { sourceIDs[item.id] = it }
        val served = sources?.firstOrNull()?.DefaultAudioStreamIndex
        return (sources?.firstOrNull()?.MediaStreams ?: emptyList()).mapNotNull { s ->
            val kind = when (s.Type) { "Audio" -> MediaTrack.Kind.audio; "Subtitle" -> MediaTrack.Kind.subtitle; else -> return@mapNotNull null }
            MediaTrack(id = s.Index.toString(), kind = kind, language = s.Language,
                       title = s.DisplayTitle ?: s.Title ?: s.DisplayLanguage ?: s.Codec ?: "",
                       isDefault = s.IsDefault ?: false, isForced = s.IsForced ?: false, hearingImpaired = s.IsHearingImpaired ?: false,
                       isSelected = kind == MediaTrack.Kind.audio && served != null && s.Index == served)
        }
    }

    /**
     * Local trailer extra of the movie (or, for an episode, its series) via the same PlaybackInfo flow; null when none.
     * RemoteTrailers are YouTube links the player can't play, so they are ignored.
     */
    override suspend fun trailer(item: MediaItem, session: String): PlaybackSource? {
        val owner = if (item.kind == MediaItem.Kind.episode) (item.seriesID ?: item.id) else item.id
        val extras = HTTP.json(request("/Users/$userID/Items/$owner/LocalTrailers")) { o -> (o as JSONArray).objects().map { it.getString("Id") } }
        val id = extras.firstOrNull() ?: return null
        return playbackSource(itemID = id, startingAt = 0.0, session = session)
    }

    /**
     * Best-effort kill of the transcode last started for `session` (DELETE /Videos/ActiveEncodings; Jellyfin requires the
     * PlaySessionId, Emby accepts it). A direct-play source stores an id too, which makes the DELETE a harmless no-op.
     * Gives up after 5 s: the guide's preview and the player's next load wait for it.
     */
    override suspend fun stopPlayback(session: String) {
        val id = sessions.remove(session) ?: return
        val stop = request("/Videos/ActiveEncodings", query = mapOf("DeviceId" to deviceID, "PlaySessionId" to id), method = "DELETE").also { it.timeoutInterval = 5.0 }
        runCatchingNonCancel { HTTP.data(stop) }
    }

    /**
     * POST /Sessions/Playing, …/Progress and …/Stopped, as both servers' own apps send them. Start and progress name the
     * play session and the audio and subtitle that play: Jellyfin (up to 10.11) stores a report's two indices as the
     * account's choice for the item, a missing one included. The stop names no play session: Jellyfin would end its
     * transcode, and the app stops its own streams.
     */
    override suspend fun report(event: PlaybackReport, item: MediaItem, position: Double, session: String) {
        val o = JSONObject().put("ItemId", item.id).put("PositionTicks", (position * 10_000_000).toLong())
        sourceIDs[item.id]?.let { o.put("MediaSourceId", it) }
        if (event != PlaybackReport.stop) {
            sessions[session]?.let { o.put("PlaySessionId", it) }
            val p = played[item.id]
            p?.audio?.let { o.put("AudioStreamIndex", it) }
            o.put("SubtitleStreamIndex", p?.subtitle ?: -1)
        }
        if (event == PlaybackReport.playing || event == PlaybackReport.paused) {
            o.put("IsPaused", event == PlaybackReport.paused).put("EventName", if (event == PlaybackReport.paused) "Pause" else "TimeUpdate")
        }
        val path = when (event) {
            PlaybackReport.start -> "/Sessions/Playing"
            PlaybackReport.playing, PlaybackReport.paused -> "/Sessions/Playing/Progress"
            PlaybackReport.stop -> "/Sessions/Playing/Stopped"
        }
        val r = request(path, method = "POST", body = o.toString().toByteArray(Charsets.UTF_8)).also { it.timeoutInterval = 5.0 }
        runCatchingNonCancel { HTTP.data(r) }
    }

    /** Both servers' "mark played" for this user: POST /Users/{id}/PlayedItems/{item}. */
    override suspend fun markWatched(item: MediaItem) {
        HTTP.data(request("/Users/$userID/PlayedItems/${item.id}", method = "POST"))
    }

    private suspend fun playbackSource(itemID: String, startingAt: Double, session: String, tracks: TrackSelection = TrackSelection()): PlaybackSource {
        class Source(val Id: String, val SupportsDirectPlay: Boolean?, val TranscodingUrl: String?, val hevc: Boolean, val SupportsDirectStream: Boolean?,
                     val DefaultAudioStreamIndex: Int?, val DefaultSubtitleStreamIndex: Int?)
        class Info(val MediaSources: List<Source>?, val PlaySessionId: String?, val ErrorCode: String?)
        stopPlayback(session)   // a reload replaces this session's transcode instead of adding one
        // 0 = original, sent as 120 Mbps (no real cap). ponytail: the muted 788-px guide preview is capped at 4 Mbps
        // regardless, so sources above that transcode instead of remuxing; drop the cap if a software-only server can't keep up.
        var kbps = if (maxBitrateKbps > 0) maxBitrateKbps else 120_000
        if (session == "preview") kbps = minOf(kbps, 4000)
        // Chosen streams by index (PlaybackInfoDto.AudioStreamIndex / SubtitleStreamIndex, same names on Emby). -1 = no
        // subtitle: the server looks up stream index -1, finds none, and the manifest carries no sub. A chosen audio or
        // subtitle track turns direct play off so the server muxes that audio into HLS and lists text subs as renditions
        // (Jellyfin marks the chosen one DEFAULT=YES, Emby none; the player selects it); a PGS/VobSub pick is burned in.
        val direct = tracks.audioID == null && tracks.subtitle !is TrackSelection.Subtitle.track
        val audioIndex = tracks.audioID?.toIntOrNull()
        var picks = audioIndex?.let { ",\"AudioStreamIndex\":$it" } ?: ""
        when (val s = tracks.subtitle) {
            is TrackSelection.Subtitle.track -> picks += s.id.toIntOrNull()?.let { ",\"SubtitleStreamIndex\":$it" } ?: ""
            TrackSelection.Subtitle.off -> picks += ",\"SubtitleStreamIndex\":-1"
            TrackSelection.Subtitle.auto -> {}
        }
        val ticks = (startingAt * 10_000_000).toLong()
        val body = """
            {"UserId":"$userID","DeviceProfile":${deviceProfile(maxBitrate = kbps * 1000)},"StartTimeTicks":$ticks,
             "MaxStreamingBitrate":${kbps * 1000},"EnableDirectPlay":$direct,"EnableDirectStream":true,"EnableTranscoding":true,
             "AutoOpenLiveStream":true,"AllowVideoStreamCopy":true,"AllowAudioStreamCopy":true$picks}
            """.trimIndent()
        // Emby (verified on 4.10) reads the stream indices and the direct-play switch from the QUERY STRING only (its own web
        // client sends them there), while Jellyfin reads the body. Send both so one request shape works on either server.
        val query = mutableMapOf("UserId" to userID, "StartTimeTicks" to "$ticks", "MaxStreamingBitrate" to "${kbps * 1000}",
                                 "EnableDirectPlay" to "$direct", "EnableDirectStream" to "true", "EnableTranscoding" to "true")
        if (!tracks.isDefault) {
            var sid = sourceIDs[itemID]
            if (sid == null) {   // the picker always lists tracks first; this is the fallback for a direct call
                sid = runCatchingNonCancel {
                    HTTP.json(request("/Users/$userID/Items/$itemID", query = mapOf("Fields" to "MediaSources"))) {
                        (it as JSONObject).objectsOrNull("MediaSources")?.firstOrNull()?.stringOrNull("Id")
                    }
                }
            }
            sid?.let { query["MediaSourceId"] = it }
        }
        if (audioIndex != null) query["AudioStreamIndex"] = "$audioIndex"
        when (val s = tracks.subtitle) {
            is TrackSelection.Subtitle.track -> s.id.toIntOrNull()?.let { query["SubtitleStreamIndex"] = "$it" }
            TrackSelection.Subtitle.off -> query["SubtitleStreamIndex"] = "-1"
            TrackSelection.Subtitle.auto -> {}
        }
        val info = HTTP.json(request("/Items/$itemID/PlaybackInfo", query = query, method = "POST", body = body.toByteArray(Charsets.UTF_8))) { o ->
            (o as JSONObject).let { i ->
                Info(i.objectsOrNull("MediaSources")?.map { Source(it.getString("Id"), it.boolOrNull("SupportsDirectPlay"), it.stringOrNull("TranscodingUrl"),
                    it.objectsOrNull("MediaStreams").orEmpty().any { m -> m.stringOrNull("Type") == "Video" && m.stringOrNull("Codec")?.lowercase() in setOf("hevc", "h265") },
                    it.boolOrNull("SupportsDirectStream"), it.intOrNull("DefaultAudioStreamIndex"), it.intOrNull("DefaultSubtitleStreamIndex")) },
                     i.stringOrNull("PlaySessionId"), i.stringOrNull("ErrorCode"))
            }
        }
        val play = info.PlaySessionId
        if (play != null) sessions[session] = play else sessions.remove(session)
        refusal(info.ErrorCode)?.let { throw MediaServerError.refused(it) }
        val src = info.MediaSources?.firstOrNull() ?: throw MediaServerError.invalidResponse("no MediaSources for $itemID")
        val subtitle = when (val s = tracks.subtitle) {
            is TrackSelection.Subtitle.track -> s.id.toIntOrNull() ?: -1
            TrackSelection.Subtitle.off -> -1
            TrackSelection.Subtitle.auto -> src.DefaultSubtitleStreamIndex ?: -1
        }
        sourceIDs[itemID] = src.Id
        played[itemID] = Played(audioIndex ?: src.DefaultAudioStreamIndex, subtitle)
        // An audio pick turns direct play off, and for a file that needs nothing done (an mp4 with its one AAC track) Emby
        // then answers "direct stream" with no TranscodingUrl: play the file as it is.
        // ponytail: a non-default audio pick on such a file plays its default audio; send it to HLS if that ever matters.
        if (src.SupportsDirectPlay == true || (src.TranscodingUrl == null && src.SupportsDirectStream == true)) {
            return PlaybackSource(url = url("/Videos/$itemID/stream", query = mapOf(
                "Static" to "true", "MediaSourceId" to src.Id, "DeviceId" to deviceID, "api_key" to token)), startsAtOffset = false)
        }
        var path = src.TranscodingUrl ?: throw MediaServerError.invalidResponse("no playable source for $itemID")
        if (!path.startsWith("/")) path = "/$path"
        val (p, subInPlaylist) = segments(path, kind, tracks.subtitle is TrackSelection.Subtitle.track, src.hevc)
        path = p
        // Emby omits the token from TranscodingUrl; Jellyfin includes it (api_key= or, 10.9+, ApiKey=).
        if (!path.lowercase().contains("api_key=") && !path.lowercase().contains("apikey=")) {
            path += (if (path.contains("?")) "&" else "?") + "api_key=" + token
        }
        val url = baseURL + path
        if (runCatching { URI(url) }.isFailure) throw MediaServerError.invalidResponse("bad TranscodingUrl $path")
        return PlaybackSource(url = url, startsAtOffset = false, subtitleInPlaylist = subInPlaylist)
    }

    override fun artworkURL(path: String?): String? =
        path?.let { url(it, query = mapOf("maxWidth" to "600", "api_key" to token)) }

    // MARK: - HTTP

    private fun url(path: String, query: Map<String, String>): String =
        baseURL + path + queryString(query.entries.sortedWith { a, b -> swiftCompare(a.key, b.key) }.map { it.key to it.value })

    /**
     * MediaBrowser auth on every request. Jellyfin reads `Authorization`, Emby reads `X-Emby-Authorization` /
     * `X-Emby-Token`; each ignores the other's header, so send all. Emby rejects the scheme without a DeviceId.
     */
    private fun request(path: String, query: Map<String, String> = emptyMap(), method: String = "GET", body: ByteArray? = null): URLRequest {
        val r = URLRequest(url(path, query), timeoutInterval = 30.0)
        r.httpMethod = method
        r.httpBody = body
        var auth = "MediaBrowser Client=\"Rerun Guide\", Device=\"${ClientDevice.device}\", DeviceId=\"$deviceID\", Version=\"${ClientDevice.version}\""
        if (token.isNotEmpty()) { auth += ", Token=\"$token\""; r.setValue(token, forHTTPHeaderField = "X-Emby-Token") }
        r.setValue(auth, forHTTPHeaderField = "Authorization")
        r.setValue(auth, forHTTPHeaderField = "X-Emby-Authorization")
        r.setValue("application/json", forHTTPHeaderField = "Accept")
        if (body != null) r.setValue("application/json", forHTTPHeaderField = "Content-Type")
        return r
    }
}
