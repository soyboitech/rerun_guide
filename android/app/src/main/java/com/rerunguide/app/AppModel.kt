package com.rerunguide.app

import android.app.ActivityManager
import android.content.Context
import android.content.SharedPreferences
import android.net.ConnectivityManager
import android.os.Build
import android.os.Bundle
import android.os.LocaleList
import android.util.Log
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.CaptioningManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import com.rerunguide.core.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** The app's one model for every composable (the Swift `@Environment(AppModel.self) var model`). */
val LocalModel = staticCompositionLocalOf<AppModel> { error("no AppModel") }

// MARK: - Persisted types

enum class Screen { welcome, address, link, login, libraries, building, profiles, guide, watch, channels, settings, search }

/** `makeChannel`: Search's page for a result that isn't on in the next 24 hours, or a film's people to make a channel of. */
sealed interface Overlay {
    data object options : Overlay
    data class info(val key: ProgramKey) : Overlay
    data object newChannel : Overlay
    data object makeChannel : Overlay
}

/** Identifies one guide cell: a channel and the slot's exact start. */
data class ProgramKey(val channelID: String, val start: Instant)

data class Profile(
    val id: String,
    val name: String,
    val colorHex: String,
    val theme: ThemeID,
    val hiddenChannelIDs: Set<String>,
    /** Starred channels (Program info › Add to favorites, or Favorite in the channel's editor), for the Favorites guide. */
    val favoriteChannelIDs: Set<String> = emptySet(),
) {
    /** `name.prefix(1)`: the first Character (grapheme cluster, so a flag, toned or ZWJ emoji, or accent stays whole). */
    val initial: String get() = if (name.isEmpty()) "" else
        name.substring(0, android.icu.text.BreakIterator.getCharacterInstance().apply { setText(name) }.next())

    fun toJson(): JSONObject = JSONObject().put("id", id).put("name", name).put("colorHex", colorHex)
        .put("theme", theme.raw).put("hiddenChannelIDs", JSONArray(hiddenChannelIDs.toList()))
        .put("favoriteChannelIDs", JSONArray(favoriteChannelIDs.toList()))

    companion object {
        /** Synthesized-Decodable in Swift: a missing key throws (and Persisted.load starts over). */
        fun fromJson(o: JSONObject) = Profile(
            o.getString("id"), o.getString("name"), o.getString("colorHex"), ThemeID.from(o.optString("theme")),
            o.getJSONArray("hiddenChannelIDs").strings().toSet(),
            o.optJSONArray("favoriteChannelIDs")?.strings()?.toSet() ?: emptySet(),   // a profile saved before favorites
        )
    }
}

/** Which channels the guide shows. */
enum class GuideFilter { all, movies, tv, favorites }
/** The guide's title after "Rerun Guide · "; null for every channel. */
val GuideFilter.title: String?
    get() = when (this) { GuideFilter.all -> null; GuideFilter.movies -> "Movies"; GuideFilter.tv -> "TV Shows"; GuideFilter.favorites -> "Favorites" }

/** Hand-written decoders here and on [Persisted]: a build that adds a property must not reset every profile, edit and
 *  the server link. Missing keys keep the defaults declared here. */
data class Settings(
    val crtLines: Boolean = true,
    val autoScroll: Boolean = true,
    val idleSeconds: Int = 8,          // 5 / 8 / 15 / 30
    val tuneMode: TuneMode = TuneMode.live,
    val trailerBreaks: Boolean = true,
    /** Streaming quality cap in kbit/s; 0 = original. Applied by the clients (Plex maxVideoBitrate, Jellyfin MaxStreamingBitrate). */
    val maxBitrateKbps: Int = 0,
    /** Preferred audio language (ISO 639-2, "spa"); null = whatever the server marks default. */
    val audioLanguage: String? = null,
    /** Station idents: the 1.5 s channel card + sting on channel change and before trailer breaks. */
    val stationIdents: Boolean = true,
    /** Attract mode: after this many minutes idle on the drifting guide the screen becomes a slow storefront wall; 0 = off. */
    val attractMinutes: Int = 3,
    /** Subtitles by default: "off" (none), "forced" (only the program's forced track), "foreign" (full subtitles while
     *  the audio is in a language the viewer doesn't speak, else as "forced"), "on". */
    val subtitleMode: String = "forced",
    /** Which language to show when subtitles are on; null = the device language, else the first subtitle track. */
    val subtitleLanguage: String? = null,
    /** What attract mode shows: "wall" (the storefront wall), "logo" (the bouncing Rerun Guide logo) or "soyboi" (the mascot). */
    val screensaver: String = "wall",
    /** One trailer break in 15 opens with the bundled Soyboi spot. */
    val houseSpots: Boolean = true,
    /** Apple TV's Match frame rate and HDR; kept here in lock step (no Android row yet). */
    val matchContent: Boolean = false,
    /** Auto off: after 4 hours without input the program pauses (`AppModel.autoOffCheck`). */
    val autoOff: Boolean = true,
) {
    fun toJson(): JSONObject = JSONObject().put("crtLines", crtLines).put("autoScroll", autoScroll)
        .put("idleSeconds", idleSeconds).put("tuneMode", tuneMode.name).put("trailerBreaks", trailerBreaks)
        .put("maxBitrateKbps", maxBitrateKbps).putOpt("audioLanguage", audioLanguage).put("stationIdents", stationIdents)
        .put("attractMinutes", attractMinutes).put("subtitleMode", subtitleMode).putOpt("subtitleLanguage", subtitleLanguage)
        .put("screensaver", screensaver).put("houseSpots", houseSpots).put("matchContent", matchContent)
        .put("autoOff", autoOff)

    companion object {
        fun fromJson(o: JSONObject): Settings {
            val d = Settings()
            val mode = o.stringOrNull("subtitleMode") ?: d.subtitleMode
            return Settings(
                crtLines = o.boolOrNull("crtLines") ?: d.crtLines,
                autoScroll = o.boolOrNull("autoScroll") ?: d.autoScroll,
                idleSeconds = o.intOrNull("idleSeconds") ?: d.idleSeconds,
                tuneMode = o.stringOrNull("tuneMode")?.let { TuneMode.valueOf(it) } ?: d.tuneMode,
                trailerBreaks = o.boolOrNull("trailerBreaks") ?: d.trailerBreaks,
                maxBitrateKbps = o.intOrNull("maxBitrateKbps") ?: d.maxBitrateKbps,
                audioLanguage = o.stringOrNull("audioLanguage"),
                stationIdents = o.boolOrNull("stationIdents") ?: d.stationIdents,
                attractMinutes = o.intOrNull("attractMinutes") ?: d.attractMinutes,
                subtitleMode = if (mode == "auto") "forced" else mode,   // earlier builds stored the mode as "auto"
                subtitleLanguage = o.stringOrNull("subtitleLanguage"),
                screensaver = o.stringOrNull("screensaver") ?: d.screensaver,
                houseSpots = o.boolOrNull("houseSpots") ?: d.houseSpots,
                matchContent = o.boolOrNull("matchContent") ?: d.matchContent,
                autoOff = o.boolOrNull("autoOff") ?: d.autoOff,
            )
        }
    }
}

/** Per-channel overrides the viewer made to an automatic channel. Custom channels store everything in their definition. */
data class ChannelEdit(
    val name: String? = null,
    val number: Int? = null,
    val order: PlayOrder? = null,
    val tuneMode: TuneMode? = null,
    val trailerBreaks: Boolean? = null,
) {
    /** With what `d` changes of the channel as it `was`, and only that: what the viewer left alone follows the automatic
     *  channel, whose name, number and order move with the library. */
    fun recording(d: ChannelDefinition, was: ChannelDefinition) = ChannelEdit(
        name = if (d.name != was.name) d.name else name, number = if (d.number != was.number) d.number else number,
        order = if (d.order != was.order) d.order else order, tuneMode = if (d.tuneMode != was.tuneMode) d.tuneMode else tuneMode,
        trailerBreaks = if (d.trailerBreaks != was.trailerBreaks) d.trailerBreaks else trailerBreaks,
    )

    fun toJson(): JSONObject = JSONObject().putOpt("name", name).putOpt("number", number).putOpt("order", order?.rawValue)
        .putOpt("tuneMode", tuneMode?.name).putOpt("trailerBreaks", trailerBreaks)

    companion object {
        fun fromJson(o: JSONObject) = ChannelEdit(
            o.stringOrNull("name"), o.intOrNull("number"), o.stringOrNull("order")?.let { PlayOrder.from(it) ?: throw JSONException("order $it") },
            o.stringOrNull("tuneMode")?.let { TuneMode.valueOf(it) }, o.boolOrNull("trailerBreaks"),
        )
    }
}

data class ServerConfig(
    val kind: ServerKind,
    val baseURL: String,
    val name: String,
    val userID: String? = null,    // Emby/Jellyfin
    /** Plex: every address plex.tv listed (a typed one first) and the server's machineIdentifier, so phones and tablets
     *  can switch between the LAN and public addresses as they move (`AppModel.pickPlexAddress`; a plain-http one only
     *  on the server's own network). null for older links. */
    val addresses: List<PlexAddress>? = null,
    val machineID: String? = null,
) {
    /** Which server and account a cached library belongs to (`LibraryCache`): the Plex machine, or the address, plus the user. */
    val link: String get() = "${kind.rawValue}|${machineID ?: baseURL}|${userID ?: ""}"

    /** ponytail: a list saved by an earlier build has no relay flag, so a link already on Plex Relay gets no relay cap
     *  and reads " · Remote" until a sign-in or an address move saves the list again; fetch it from plex.tv once at
     *  launch if relay viewers report stalls. */
    fun makeServer(token: String, deviceID: String, maxBitrateKbps: Int = 0): MediaServer = when (kind) {
        ServerKind.plex -> PlexClient(baseURL, token, clientID = deviceID, serverName = name, maxBitrateKbps = maxBitrateKbps,
                                      relay = addresses?.firstOrNull { it.url == baseURL }?.relay == true)
        ServerKind.emby, ServerKind.jellyfin -> JellyfinClient(baseURL, token, userID = userID ?: "", deviceID = deviceID, kind = kind, serverName = name, maxBitrateKbps = maxBitrateKbps)
        ServerKind.demo -> DemoMediaServer()
    }

    fun toJson(): JSONObject = JSONObject().put("kind", kind.name).put("baseURL", baseURL).put("name", name)
        .putOpt("userID", userID).putOpt("addresses", addresses?.let { a -> JSONArray(a.map { it.toJson() }) })
        .putOpt("machineID", machineID)

    companion object {
        fun fromJson(o: JSONObject) = ServerConfig(
            ServerKind.valueOf(o.getString("kind")), o.getString("baseURL"), o.getString("name"), o.stringOrNull("userID"),
            o.optJSONArray("addresses")?.objects()?.map { PlexAddress.fromJson(it) }, o.stringOrNull("machineID"),
        )
    }
}

/** Any property added to the types inside (Profile, ServerConfig, ChannelDefinition) must be nullable, or get the same
 *  missing-key treatment. */
data class Persisted(
    val profiles: List<Profile> = listOf(Profile("p1", "You", "#f0a33a", ThemeID.LATE, emptySet())),
    val currentProfileID: String = "p1",
    val settings: Settings = Settings(),
    val channelEdits: Map<String, ChannelEdit> = emptyMap(),
    val customChannels: List<ChannelDefinition> = emptyList(),
    /** null = every library. */
    val selectedLibraryIDs: List<String>? = null,
    val serverConfig: ServerConfig? = null,
    val lastChannelID: String? = null,
    val guideFilter: GuideFilter = GuideFilter.all,
    /** The rules the state was saved under (`OrderMigration`). An older build saved none: 1. */
    val version: Int = OrderMigration.version,
) {
    /** The custom channels that air a playlist or a collection go under a key of their own, "listChannels", so a build
     *  that does not know those chips still reads the rest of the state (a chip it cannot read fails it whole). */
    fun toJson(): JSONObject = JSONObject()
        .put("profiles", JSONArray(profiles.map { it.toJson() }))
        .put("currentProfileID", currentProfileID)
        .put("settings", settings.toJson())
        .put("channelEdits", JSONObject().also { o -> channelEdits.forEach { (k, v) -> o.put(k, v.toJson()) } })
        .put("customChannels", JSONArray(customChannels.filter { it.listID == null }.map { it.toJson() }))
        .put("listChannels", JSONArray(customChannels.filter { it.listID != null }.map { it.toJson() }))
        .putOpt("selectedLibraryIDs", selectedLibraryIDs?.let { JSONArray(it) })
        .putOpt("serverConfig", serverConfig?.toJson())
        .putOpt("lastChannelID", lastChannelID)
        .put("guideFilter", guideFilter.name)
        .put("version", version)

    fun save() { AppModel.defaults.edit().putString("persisted", toJson().toString()).apply() }

    companion object {
        fun fromJson(o: JSONObject): Persisted {
            val d = Persisted()
            return Persisted(
                profiles = o.optJSONArray("profiles")?.objects()?.map { Profile.fromJson(it) } ?: d.profiles,
                currentProfileID = o.stringOrNull("currentProfileID") ?: d.currentProfileID,
                settings = o.optJSONObject("settings")?.let { Settings.fromJson(it) } ?: d.settings,
                channelEdits = o.optJSONObject("channelEdits")?.let { e -> e.keys().asSequence().associateWith { ChannelEdit.fromJson(e.getJSONObject(it)) } } ?: d.channelEdits,
                customChannels = (o.optJSONArray("customChannels")?.objects()?.map { ChannelDefinition.fromJson(it) } ?: d.customChannels) +
                    (o.optJSONArray("listChannels")?.let { ChannelDefinition.lenient(it) } ?: emptyList()),   // one at a time: never fails the rest
                selectedLibraryIDs = o.optJSONArray("selectedLibraryIDs")?.strings(),
                serverConfig = o.optJSONObject("serverConfig")?.let { ServerConfig.fromJson(it) },
                lastChannelID = o.stringOrNull("lastChannelID"),
                guideFilter = o.stringOrNull("guideFilter")?.let { GuideFilter.valueOf(it) } ?: d.guideFilter,
                version = o.intOrNull("version") ?: 1,
            )
        }

        fun load(): Persisted {
            val s = AppModel.defaults.getString("persisted", null) ?: return Persisted()
            val p = try { fromJson(JSONObject(s)) }
            catch (e: Exception) { Log.w("Persisted", "load: $e"); return Persisted() }   // genuine corruption, not a missing key
            // An older build's state: its edits lose the Shuffles it saved by default, and it is saved at this version at once.
            val edits = p.channelEdits.toMutableMap()
            if (!OrderMigration.migrate(p.version, edits, { it.order }) { it.copy(order = null) }) return p
            return p.copy(channelEdits = edits, version = OrderMigration.version).also { it.save() }
        }
    }
}

/** What's on the screen while watching. Mirrors the prototype's `w`. */
data class Playback(
    val channelID: String,
    val mode: Mode,
    /** For `.start`: the slot being replayed and the player position bookkeeping (`ProgramClock`). */
    val programStart: Instant,
    val offset: Double = 0.0,                  // seconds into the program at `startedAt`
    val startedAt: Instant = Instant.now(),
    val paused: Boolean = false,
    /** The slot that was on when we tuned, kept until it ends so a library refresh (which can move today's schedule: a
     *  title is gone, or came before today) can't swap the program under the viewer. null = derive from the schedule. */
    val slot: Slot? = null,
    /** Per-program track override from the banner picker (or the subtitle fallback), for `itemID` only; null or another
     *  item = resolve from Settings. Kept by a re-tune to the same program (Start over, Back to live); any other tune drops it. */
    val tracks: TrackOverride? = null,
    /** `slot` was started from its beginning (`tune` in `.start`), so at 90% `watchTick` marks it watched on the server
     *  and clears this. Play/Pause and the 10 s skips keep it on the same slot, Home from live drops it (unless `markDue`),
     *  any tune makes a new playback. */
    val fromStart: Boolean = false,
    /** `watchTick` saw 90% with no server: this slot's break may still report it once it's back. */
    val markDue: Boolean = false,
    /** Paused by the system, not the viewer: a call, an alarm or the assistant took the audio (`audioInterrupted`).
     *  WatchScreen keeps a held player asked to play, and the program plays on when it does. The viewer's own Play
     *  (once the call is over), a skip, another tune and the sleep timer end it too. */
    val held: Boolean = false,
) {
    enum class Mode { live, start }
    /** `subtitleSet`: the subtitle was set here (a Subtitles row, or the fallback's Off), so an Audio pick leaves it alone. */
    data class TrackOverride(val itemID: String, val selection: TrackSelection, val subtitleSet: Boolean = false)
}

data class Toast(val message: String, val n: Int)

/** The stand-by card (WatchScreen): why the program on screen has no picture, in one plain sentence, the technical text
 *  under it, and whether the app tries again by itself (not what the server refused). */
data class StandBy(val sentence: String, val detail: String? = null, val tries: Boolean = true) {
    companion object {
        /** The sentence for a device with no network at all, whatever asked for one. */
        val offline: String get() = "This ${Platform.device} is offline."
    }
}

/** Scroll/focus bookkeeping for the guide's drifting grid. Not observed: it changes every frame while drifting.
 *  A class, not a data class: nothing ever copies it (it is only replaced whole by `guideReset`). */
class GuideScroll {
    var pos = 0f                            // current translateY of the row track, in points (remote held)
    var row = 0                             // focused row index on the doubled track
    var focusTime: Instant = Instant.now()  // "focus time": start of the focused cell clamped to the window
    var resumeOffset = 0f                   // drift offset to resume from, 0 ..< half-track height
    var driftStart: Instant = Instant.now() // when the current drift began (offset = resumeOffset + elapsed × speed, mod half)
    var speed = 22f                         // pt/s, the design handoff's default drift speed
    var cut = false                         // the last move was a page (`guidePage`): drawn at once, no glide
}

/** A guide cell resolved: the Swift `(channel: Channel, slot: Slot)` tuple. Destructures like it: `val (ch, slot) = …`. */
data class ChannelSlot(val channel: Channel, val slot: Slot)

/** `AppModel.resolve`'s `(auto:, channels:)` tuple. */
data class Resolved(val auto: List<ChannelDefinition>, val channels: List<Channel>)

// MARK: - Model

/** One object holds the whole app state; screens are pure functions of it and press handlers mutate it.
 *  This file holds the shared core (ported from the design prototype's Component). Screen-specific handlers live in `AppModel*.kt`.
 *  [context]: the application's. [launchArgs]: the launch Intent's extras in debug builds (the Swift launch arguments), else null. */
class AppModel(val context: Context, launchArgs: Bundle? = null) {
    /** Every coroutine the model starts (the Swift `Task {}`s): Main, like the @MainActor model. */
    val scope = MainScope()

    // navigation
    var screen by mutableStateOf(Screen.welcome)
    var overlay by mutableStateOf<Overlay?>(null)
    /** Generic focus index for list-like screens (the prototype's `fi`). */
    var focusIndex by mutableIntStateOf(0)
    /** RootView: the window is taller than wide on a screen with a portrait layout (`portraitReady`), drawn by
     *  Portrait*.kt instead of on the stage. Portrait never draws the TV banner, its track list or a held TV guide, so
     *  turning upright puts them away: hidden, they would take the next Back. */
    private var portraitState by mutableStateOf(false)
    var portrait: Boolean
        get() = portraitState
        set(v) { val up = v && !portraitState; portraitState = v; if (up) { hideBanner(); guideRelease() } }
    /** Now playing's full-screen button (phones held upright): the TV player, which turns the phone sideways. Back, or
     *  leaving Now playing, ends it. */
    var fullScreen by mutableStateOf(false)

    // server + library
    var server by mutableStateOf<MediaServer?>(null)
    var persisted by mutableStateOf(Persisted())
    private var libraryState by mutableStateOf<List<MediaItem>>(emptyList())
    var library: List<MediaItem>
        get() = libraryState
        set(v) { libraryState = v; movies = v.filter { it.kind == MediaItem.Kind.movie }; kidsMovies = movies.filter { isKidsFilm(it) }; moviesTo13 = movies.filter { TrailerTries.upTo13(it.contentRating) }; searchIndex = null }
    /** The library's films, kept with it: trailer breaks pick from these after the channel's own. */
    private var movies: List<MediaItem> = emptyList()
    /** Those made for children (`isKidsFilm`): after a kids' program or film a break takes only these from the library. */
    private var kidsMovies: List<MediaItem> = emptyList()
    /** Those rated PG-13 or below: what a channel without films takes after a program rated so too. */
    private var moviesTo13: List<MediaItem> = emptyList()
    var librarySections by mutableStateOf<List<LibrarySection>>(emptyList())
    private var channelsState by mutableStateOf<List<Channel>>(emptyList())
    /** Every channel, sorted by number, hidden ones included. */
    var channels: List<Channel>
        get() = channelsState
        set(v) { channelsState = v; dayCache = HashMap() }
    /** Lineup days by the day's start: a channel's day depends on the channels scheduled before it (nothing airs on two
     *  at once), so a day is scheduled for the whole lineup at once. Cleared whenever `channels` changes. */
    var dayCache = HashMap<Long, HashMap<String, List<Slot>>>()
    /** The automatic definitions from the last rebuild, so "Reset to automatic" needs no second library pass. */
    var autoDefinitions: List<ChannelDefinition> = emptyList()
    /** Candidates for the New-channel picker, computed once when the kind is chosen (otherwise a 20k-item scan would run per press). */
    var candidateCache by mutableStateOf<List<ChannelBuilder.Candidate>>(emptyList())
    /** The library ids each playlist or collection channel airs, by list (`ChannelBuilder.listItems`): read when such a
     *  channel is made and again with every full library load, and cached beside the library (`ListCache`). */
    var lists: Map<String, List<String>> = emptyMap()
    /** The server's playlists and collections that are channels by themselves (`ChannelBuilder.automaticLists`), from the
     *  last full load. null: this link's were never read. */
    var autoLists: List<RuleChip>? = null
    /** The New channel picker's server requests (`askLists`, `askMembers`): a count that Back and the picker opening move
     *  on, so a late answer is dropped, and whether one is out (Select waits for it). */
    var listAsk = 0
    var listAsking = false
    private var libraryGen = 0
    /** Items the open-the-app check (`checkRecentlyAdded`) found since the last full load, which folds them into `library`.
     *  The channels have them at once: one that shows what's new airs a title the day it is added, the others from the next
     *  (`GuideGenerator.schedule`). */
    var freshItems: List<MediaItem> = emptyList()
        set(v) { field = v; searchIndex = null }
    private var checkingRecent = false
    /** The newest items the last open-the-app check saw, by id and duplicate key: the same list again has nothing new (a
     *  4K copy merged away would otherwise look new on every open), but an item the server matched since may be a copy. */
    private var lastRecent = emptyList<String>()
    private var rebuildGen = 0
    /** The day `channels` were made for (`dayTurned`). */
    private var lineupDay: Instant? = null
    /** When the app last went looking for a Plex server that stopped answering (at most once a minute). */
    private var lastPlexRecovery: Instant? = null
    /** The check a refused request started (`checkSignIn`), while it runs, and when one last found the sign-in good. */
    private var signInCheck: Job? = null
    private var signInGood: Instant? = null
    /** The network last reported ("" offline, null before the first report, which is the one the app started on). */
    private var network: String? = null
    /** Bumped by every address pick: one that finishes after a newer one started (Wi-Fi off then on) changes nothing. */
    var pickGen = 0
        private set
    /** A plain-http link's launch loads, held for the pick that revives its client (on whatever screen that happens). */
    private var launchLoad = false
    var libraryLoading by mutableStateOf(false)
    var libraryError by mutableStateOf<String?>(null)

    // onboarding
    var serviceKind by mutableStateOf(ServerKind.plex)
    var address by mutableStateOf("")
    var username by mutableStateOf("")
    var password by mutableStateOf("")
    var linkCode by mutableStateOf<String?>(null)
    var linked by mutableStateOf(false)
    var authError by mutableStateOf<String?>(null)
    var authBusy by mutableStateOf(false)
    /** Servers found on the local network (LocalDiscovery, no token), or returned by a Plex PIN (with the server's token)
     *  or an Emby PIN (with the server's Emby Connect access key). */
    var foundServers by mutableStateOf<List<PlexServer>>(emptyList())
    var discovering by mutableStateOf(false)
    /** The account the link signed in, while its servers are listed: the plex.tv token, or the Emby Connect user id. */
    var pendingToken by mutableStateOf<String?>(null)
    /** Bumped by go(), by each sign-in step and by a press that drops one (`pressAddress`): a step still in flight when the
     *  viewer leaves (even for the same screen again) is dropped, result, error and busy flag alike. */
    var authSerial = 0
    var librarySelection by mutableStateOf<Set<String>>(emptySet())
    var builtCount by mutableIntStateOf(0)
    /** The PIN / Quick Connect poll loop (AppModel+Onboarding's `static var linkTask`); cancelled on Back and on restart. */
    var linkTask: Job? = null

    // guide
    var focused by mutableStateOf<ProgramKey?>(null)
    var remoteHeld by mutableStateOf(false)
    var windowOffset by mutableIntStateOf(0)            // 0...maxWindowOffset, 30-min pages ahead
    var guideScroll = GuideScroll()
    /** The launch's first guide with channels held still for [LAUNCH_HOLD_SECONDS] (see `holdForLaunch`). */
    var launchHeld = false

    // watch
    var playback by mutableStateOf<Playback?>(null)
    /** The program on screen has no picture and the player shows its stand-by card: up until a picture is there, also
     *  while the app tries again by itself. Another tune, the program's end, the viewer's own try and leaving end it too. */
    var standBy by mutableStateOf<StandBy?>(null)
    /** WatchScreen: the picture runs (`pictureTurned`); a tune begins without one. A program started over waits while it
     *  doesn't. Not in `Playback`, so a pause or a skip, which make a new one, keep it. */
    var pictureRuns by mutableStateOf(false)
    /** The program that had its quiet second try (`StreamRetries.failed`): one for each tune, which clears it. */
    var retriedSlot: Slot? = null
    var bannerVisible by mutableStateOf(false)
    var bannerFocus by mutableIntStateOf(-1)
    /** The banner's progress bar has the remote (Up from its buttons, while `bannerFocus` ≥ 0): Left / Right skip. */
    var barFocused by mutableStateOf(false)
    /** The banner's ⏪ (−1) or ⏩ (+1) above the playhead for a second after a skip; 0 when none. */
    var skipCue by mutableIntStateOf(0)
    /** The skips, for the player: how many there have been and how far they moved the program in all, in seconds (a sum,
     *  so two skips between two looks at it are not one). WatchScreen's player moves the picture as far inside the stream
     *  it has, and asks for the stream again from the new spot only when that one does not reach, or is `stale`:
     *  paused so long that the server has likely dropped it (`stalePause`). */
    var seek by mutableStateOf(Seek())
    data class Seek(val n: Int = 0, val moved: Double = 0.0, val stale: Boolean = false)
    /** The banner's Audio or Subtitles list, open over its button. */
    var trackMenu by mutableStateOf<TrackMenu?>(null)
    /** While paused: when the program's art takes the screen (`pauseArtDelay` after the pause or the last press). */
    var pauseArtAt by mutableStateOf<Instant?>(null)
    /** The banner's Sleep chip: the whole second the program pauses on, the choice (0 = End of program) and whether the
     *  one-minute toast has gone. Not saved: leaving the player ends it. `warned` flips in place, not as a state change:
     *  that would rebuild the stage's spoken line (a live region), and TalkBack would read it all over the toast. */
    var sleep by mutableStateOf<Sleep?>(null)
    data class Sleep(val at: Instant, val minutes: Int, var warned: Boolean = false)
    /** Auto off (`autoOffCheck`): the last press, tap, click, tune or return to the app (`noteInput`), and when the
     *  one-minute warning went up since. Not Compose state: every touch writes it. */
    var lastInput: Instant = Instant.now()
    var autoOffWarnedAt: Instant? = null
    /** Start over: the VHS rewind on screen, from where the program was (see `tune()`). */
    var rewind by mutableStateOf<Rewind?>(null)
    /** `length`: how long the rewind plays (its counter runs back for 1.1 s, holds, and fades out by then). */
    data class Rewind(val from: Double, val started: Instant) { companion object { const val length = 1.4 } }
    /** Attract mode is on screen (the guide has been drifting untouched for `settings.attractMinutes`). */
    var attracting by mutableStateOf(false)
    /** Bumped by `tune()` on every channel change, together with `flips`; the ident card keys off it. A start-over from the
     *  guide rewinds instead: no bump, and `flips` goes to 0 so the new watch screen has no static to show. */
    var identSerial by mutableIntStateOf(0)
    /** Bumped on the way back from the Home screen: the guide's preview reloads on it (its stream was stopped). */
    var foregroundSerial by mutableIntStateOf(0)
    var backgrounded = false
    /** Back from Home, a plain-http link's address is still being picked (`returnedToForeground`): a program that comes on
     *  meanwhile waits for it, with no word yet that the server is silent. */
    var pickingFirst = false
    /** Set by `toGuide`, taken by the guide's preview: its first load skips the 1.5 s dwell for a focus to settle (the
     *  focus is where it stays) and waits instead for `watchStop`, never longer. */
    var previewNow: Instant? = null
    /** The stop of the player's stream, kept so the guide's preview and the player's next load can wait for it: Plex
     *  names the next stream by the same session, and a stop still on its way would end it. `stopWatch` starts it. */
    var watchStop: Job? = null
    /** The program a progress report follows (`reportTick`), and the chain every report goes through, each after the one
     *  before it, so a late one never lands after its stop. */
    var reporting: ProgressReport? = null
    var reportTail: Job? = null
    /** The program this viewing's report is or was for: one report per viewing, so one that ended (live again, say) has
     *  no second start on the same program behind the clock (a pause, a skip back). Starting it over clears it (`tune`),
     *  and so does a report the player's going ended (`endReport`). */
    var reportedSlot: Slot? = null
    /** A started-over program that was playing when the app left: it was held at its position and plays on return. */
    var resumeAfterBackground = false
    /** Phones and tablets: the program is playing on in a picture-in-picture window (MainActivity), which shows the picture alone. */
    var pip by mutableStateOf(false)
    /** Tracks of the program on screen, loaded by WatchScreen; drives the banner's Audio / Subtitles actions. */
    var playbackTracks by mutableStateOf<List<MediaTrack>>(emptyList())
    /** The break trailer on screen, kept by WatchScreen from its load for the key on screen; TalkBack names its film. */
    var trailerOnAir by mutableStateOf<MediaItem?>(null)
    var flips by mutableIntStateOf(0)
    /** Bumped by every `tune()`: the player reloads on it, so Play/Pause (which only changes `playback.mode`) does not. */
    var tunes by mutableIntStateOf(0)

    // channel editor
    var channelSelection by mutableStateOf<String?>(null)   // null = "New channel" row
    var channelColumn by mutableIntStateOf(0)
    var channelFieldIndex by mutableIntStateOf(0)
    var numberDraft by mutableStateOf<String?>(null)
    var newChannelStep by mutableIntStateOf(0)
    var newChannelType by mutableStateOf<ChannelBuilder.CandidateKind?>(null)
    /** Non-null while a text field owns the remote (server address, username, channel name…). */
    var editingField by mutableStateOf<String?>(null)

    /** Number keys on the guide or the player: the digits typed so far (AppModelWatch). `missing`: the number had no
     *  channel, and the box says so for a moment. */
    var channelEntry by mutableStateOf<ChannelEntry?>(null)
    data class ChannelEntry(val digits: String, val missing: Boolean = false)
    /** What the box last said, which it fades out showing: a third digit tunes (and so closes it) in the same press. */
    var lastEntry by mutableStateOf<ChannelEntry?>(null)

    // search (Options › Search, AppModelSearch)
    private var searchQueryState by mutableStateOf("")
    var searchQuery: String
        get() = searchQueryState
        set(v) { searchQueryState = v; searchResults = TitleSearch.search(v, titleIndex) }
    var searchResults by mutableStateOf<List<TitleSearch.Entry>>(emptyList())
    /** The page's row: 0 the text field, i the result `searchResults[i - 1]`. Its own index, kept while an overlay over the
     *  page uses `focusIndex`. */
    var searchFocus by mutableIntStateOf(0)
    /** When each entry airs next, worked out as the page opens and again on its clock (`refreshAirings`). */
    var searchAirings by mutableStateOf<Map<String, TitleSearch.Airing>>(emptyMap())
    /** Make a channel from a film: its director(s) and lead actors with enough films, once asked for. */
    var makePeople by mutableStateOf<List<Pair<ChannelBuilder.CandidateKind, ChannelBuilder.Candidate>>?>(null)
    /** The library's titles keyed for matching (`titleIndex`); dropped whenever the library changes. */
    var searchIndex: TitleSearch.Index? = null

    var toast by mutableStateOf<Toast?>(null)

    // Navigation state for confirmations, return paths and cancellable loads (owned by the screen handlers that use it).
    /** Settings › Sign out needs a second press within a few seconds. */
    var signOutArmed by mutableStateOf(false)
    /** Deleting a channel or a profile, and resetting an edited channel, need one too (`armDelete`): the id that waits for it. */
    var deleteArmed by mutableStateOf<String?>(null)
    /** Where the Libraries screen returns to: null = first-run onboarding (welcome), .settings = re-pick from Settings. */
    var librariesOrigin by mutableStateOf<Screen?>(null)
    /** Profiles screen: index of the tile whose Rename / Delete row is open, with `profileMenuIndex` as the focused action. */
    var profileMenu by mutableStateOf<Int?>(null)
    var profileMenuIndex by mutableIntStateOf(0)
    /** The in-flight library load started by the Building screen, so Back can cancel it. */
    var loadTask: Job? = null

    private val timers = HashMap<String, Job>()

    /** Debug-only launch hook; cleared once used. */
    var tuneOverride: Int? = null
    /** Debug-only `spotOverride`: the next load opens with the spot, break or not. */
    var spotOverride = false
    /** Debug-only `attractMinutesOverride`: the attract delay for this run, never saved into settings. */
    var attractOverride: Int? = null
    /** Debug-only `autoOffMinutesOverride`: Auto off's wait for this run (`autoOffAfter`), never saved into settings. */
    var autoOffOverride: Int? = null

    /** Options menu rows (AppModel+Overlays' `OptionRow`; nested here because Kotlin extensions can't add types). */
    enum class OptionRow { profile, guide, movies, tv, favorites, search, goTo, channels, settings, theme }

    /** One Program-info action (AppModel+Overlays' `InfoAction`). `widest`: the longest the label gets (Add to favorites
     *  turns into Remove from favorites), so a row sized for it never resizes when the button is pressed. */
    class InfoAction(val label: String, val widest: String? = null, val run: () -> Unit)

    companion object {
        /** UserDefaults.standard: one SharedPreferences file, opened by the first AppModel. */
        lateinit var defaults: SharedPreferences
        /** The Caches directory (LibraryCache). */
        lateinit var cacheDir: File
        /** The device's normal heap limit. `largeHeap` is there for the library: the picture cache and the player's buffer,
         *  which fill whatever they are given, stay a share of this. */
        var heapBytes = 0L
        /** Left out of backups and device transfers (`noBackupFilesDir`). */
        lateinit var noBackupDir: File

        /** In a file Android never backs up: a restored or transferred phone must not sign in as this one. Older builds kept
         *  it in the backed-up prefs; it moves here once. */
        val deviceID: String by lazy {
            val f = File(noBackupDir, "deviceID")
            runCatching { f.readText() }.getOrNull()?.takeIf { it.isNotEmpty() } ?: run {
                val id = defaults.getString("deviceID", null) ?: UUID.randomUUID().toString().uppercase()
                if (runCatching { f.writeText(id) }.isSuccess) defaults.edit().remove("deviceID").apply()
                id
            }
        }

        const val windowSpan: Double = 90 * 60.0
        /** How many 30-min pages Right can move the window ahead: the last one ends 3 days past the current half hour. */
        const val maxWindowOffset = 3 * 48 - 3

        /** The system's caption settings and accessibility requests (`captionsAlwaysOn`, `audioDescriptions`). */
        private var captioning: CaptioningManager? = null
        private var accessibility: AccessibilityManager? = null
        /** The device's captions are on (its Accessibility settings, Captions): read as each program loads. */
        val captionsAlwaysOn: Boolean get() = captioning?.isEnabled == true
        /** The device asks for audio descriptions (Accessibility › Audio description, Android 13 and later): read as each
         *  program loads. */
        val audioDescriptions: Boolean get() = Build.VERSION.SDK_INT >= 33 && accessibility?.isAudioDescriptionRequested == true

        private lateinit var connectivity: ConnectivityManager
        /** This device has no network at all. A failed request doesn't say so here, as URLError's `notConnectedToInternet` does. */
        val noNetwork: Boolean get() = connectivity.activeNetwork == null

        /** The device's languages in its order (Settings › System › Languages), as the ISO 639-2 codes servers use ("eng",
         *  "spa"). */
        val deviceLanguages: List<String>
            get() {
                val all = runCatching { LocaleList.getDefault().let { l -> (0 until l.size()).map { l[it] } } }.getOrNull() ?: listOf(Locale.getDefault())
                return all.mapNotNull { runCatching { it.isO3Language }.getOrNull()?.takeIf(String::isNotEmpty) }.distinct().ifEmpty { listOf("eng") }
            }
        /** The first of them: the subtitle language unless the Settings name one. */
        val deviceLanguage: String get() = deviceLanguages[0]

        private fun startOfDay(i: Instant): Instant =
            i.atZone(ZoneId.systemDefault()).toLocalDate().atStartOfDay(ZoneId.systemDefault()).toInstant()

        /** The library with each film and episode once (`Duplicates`); off the main thread, as `resolveChannels`. */
        suspend fun merged(items: List<MediaItem>, lastResort: Set<String> = emptySet()): List<MediaItem> =
            withContext(Dispatchers.Default) { Duplicates.merge(items, lastResort) }

        /** Off the main thread: a library refresh evaluates every rule chip against thousands of items. */
        suspend fun resolveChannels(library: List<MediaItem>, fresh: List<MediaItem>, edits: Map<String, ChannelEdit>, custom: List<ChannelDefinition>,
                                    lists: Map<String, List<String>> = emptyMap(), autoLists: List<RuleChip> = emptyList()): Resolved =
            withContext(Dispatchers.Default) { resolve(library, fresh, edits, custom, lists, autoLists) }

        /** `ChannelBuilder.listRows` off the main thread, as `merged`. */
        suspend fun listed(lists: Map<String, List<ListMember>>, library: List<MediaItem>): Map<String, List<String>> =
            withContext(Dispatchers.Default) { ChannelBuilder.listRows(lists, library) }

        /** Channel 99 with the editor's rename, renumber and tune mode. Never resolved from its definition: its stand-in
         *  listings are its own, and its empty rule matches the whole library. */
        fun scrambled(e: ChannelEdit?): Channel {
            val scr = Channel.scrambled
            if (e == null) return scr
            return scr.copy(definition = scr.definition.copy(
                name = e.name ?: scr.definition.name, number = e.number ?: scr.definition.number,
                tuneMode = e.tuneMode ?: scr.definition.tuneMode))
        }

        /** The lineup (which automatic channels exist, and their numbers) comes from `library`, the server's lists and what
         *  of `fresh` was there when the day began, so an item found on the day it is added never renumbers it. */
        fun resolve(library: List<MediaItem>, fresh: List<MediaItem>, edits: Map<String, ChannelEdit>, custom: List<ChannelDefinition>,
                    lists: Map<String, List<String>> = emptyMap(), autoLists: List<RuleChip> = emptyList()): Resolved {
            val today = startOfDay(Instant.now()); val early = fresh.filter { it.addedAt == null || it.addedAt!! < today }
            val auto = ChannelBuilder.automaticChannels(library + early, lists = autoLists)
            val edited = auto.map { d ->
                val e = edits[d.id] ?: return@map d
                d.copy(
                    name = e.name ?: d.name, number = e.number ?: d.number, order = e.order ?: d.order,
                    trailerBreaks = e.trailerBreaks ?: d.trailerBreaks, tuneMode = e.tuneMode ?: d.tuneMode,
                )
            }
            // A new title can renumber most of the automatic lineup, onto a number the viewer gave to another channel.
            val defs = ChannelBuilder.numberedOnce(edited, taken = custom.map { it.number }.toSet() + scrambled(edits[Channel.scrambledID]).number,
                kept = edits.filterValues { it.number != null }.keys)
            val resolved = ChannelBuilder.channels(defs + custom, library + fresh, lists = lists).toMutableList()
            if (library.isNotEmpty()) resolved.add(scrambled(edits[Channel.scrambledID]))   // channel 99 rides along with any real lineup
            // What a reset goes back to: the number it airs under, unless the viewer set one.
            return Resolved(auto.zip(defs) { a, d -> if (edits[a.id]?.number == null) a.copy(number = d.number) else a }, resolved.sortedWith(byNumber))
        }

        /** `($0.number, $0.id) < ($1.number, $1.id)`, ids in Swift's string order (core `swiftCompare`). */
        private val byNumber = Comparator<Channel> { a, b -> if (a.number != b.number) a.number.compareTo(b.number) else swiftCompare(a.id, b.id) }

        /** A request that never reached the server (as opposed to one the server refused), or found something else at its
         *  address (a certificate or an answer that isn't its own). */
        fun isUnreachable(error: Throwable): Boolean = error is IOException

        /** The server is not there for now: unreachable, this device offline, or a 5xx (it is starting up, or a proxy
         *  before it finds nobody). */
        fun isOffline(error: Throwable): Boolean = error is IOException || (error is MediaServerError.http && error.code >= 500)
    }

    init {
        defaults = context.getSharedPreferences("defaults", Context.MODE_PRIVATE)
        cacheDir = context.cacheDir
        heapBytes = context.getSystemService(ActivityManager::class.java).memoryClass * 1_048_576L
        noBackupDir = context.noBackupFilesDir
        captioning = context.getSystemService(CaptioningManager::class.java)
        accessibility = context.getSystemService(AccessibilityManager::class.java)
        connectivity = context.getSystemService(ConnectivityManager::class.java)
        persisted = Persisted.load()
        if (!applyLaunchArgs(launchArgs)) startFromSavedLink()
    }

    /** Test hooks, debug builds only (`adb shell am start … --ei tuneOverride N`), the Swift launch arguments:
     *  `attractMinutesOverride N` shortens the attract-mode delay for a run (never persisted), `autoOffMinutesOverride N`
     *  Auto off's wait (the same); `tuneOverride N` tunes to channel N as soon as the lineup is built; `spotOverride
     *  true` opens with the spot; `themeOverride midnight` starts every profile in that theme (persisted on the next
     *  save); `serversOverride N` opens the Plex server list with N stand-in servers, the second of them silent (never
     *  persisted). Returns true when it did, so the saved link is not started. */
    private fun applyLaunchArgs(args: Bundle?): Boolean {
        if (args == null) return false
        if (args.containsKey("attractMinutesOverride")) attractOverride = args.getInt("attractMinutesOverride")
        if (args.containsKey("autoOffMinutesOverride")) autoOffOverride = args.getInt("autoOffMinutesOverride")
        if (args.containsKey("tuneOverride")) tuneOverride = args.getInt("tuneOverride")
        spotOverride = args.getBoolean("spotOverride")
        args.getString("themeOverride")?.let { raw ->
            ThemeID.entries.firstOrNull { it.raw == raw }?.let { id -> persisted = persisted.copy(profiles = persisted.profiles.map { it.copy(theme = id) }) }
        }
        val standIns = args.getString("serversOverride")?.toIntOrNull() ?: args.getInt("serversOverride")
        if (standIns <= 0) return false
        serviceKind = ServerKind.plex; pendingToken = "ui-test"
        foundServers = (1..standIns).map { PlexServer(id = "sim-$it", name = "Server $it", baseURL = "http://192.168.1.$it:32400", accessToken = "ui-test", answers = it != 2) }
        address = foundServers[0].baseURL
        screen = Screen.address; focusIndex = 1
        return true
    }

    private fun startFromSavedLink() {
        val cfg = persisted.serverConfig ?: return
        rebuildServer()
        if (server == null) return
        screen = Screen.guide
        libraryLoading = true   // the cache decodes off-thread; no "Nothing to schedule" flash before it lands
        val http = !Platform.isTV && cfg.addresses != null && cfg.baseURL.startsWith("http://")
        // A plain-http link gets no client until the pick checks its address on this network (the pick's revived branch
        // builds it and loads the guide), so nothing sends the token unchecked: not a stop on the way out, not a pick a
        // newer one replaced.
        if (http) { server = null; launchLoad = true }
        scope.launch {
            if (!Platform.isTV && cfg.addresses != null) {
                // A plain-http link picks first: the guide's posters and preview carry the token, maybe to a stranger's LAN.
                // With nothing verified to move to, the server stays dropped until a later pick verifies an address.
                if (!http) loadLibrary(refresh = false)   // the cache shows meanwhile
                pickPlexAddress()
            }
            // A fresh cache skipped the full load; the new channels still catch up. Plain http: the reviving pick runs them.
            if (!http) { loadLibrary(); checkRecentlyAdded() }
        }
    }

    // MARK: Derived

    val profile: Profile get() = persisted.profiles.firstOrNull { it.id == persisted.currentProfileID } ?: persisted.profiles[0]
    val theme: Theme get() = profile.theme.theme

    /** Options and Settings both offer the theme; it lives on the profile, so each viewer keeps their own. */
    fun setTheme(id: ThemeID) {
        if (id == profile.theme) return
        updateProfile { it.copy(theme = id) }
        if (screen == Screen.guide) guideReset()   // the row pitch changes with the theme, so the drift offset is re-based
    }
    fun toggleTheme() = setTheme(if (profile.theme == ThemeID.LATE) ThemeID.MIDNIGHT else ThemeID.LATE)

    /** Assigning saves (the Swift `settings { set }`). Edit one field with `settings = settings.copy(…)` or [updateSettings]. */
    var settings: Settings
        get() = persisted.settings
        set(v) { persisted = persisted.copy(settings = v); save() }
    fun updateSettings(change: (Settings) -> Settings) { settings = change(settings) }

    val serverLabel: String get() = "${server?.serverName ?: ""} · ${server?.kind?.displayName ?: ""}" + plexRoute
    /** " · Local", " · Remote" or " · Relay": the saved Plex address in use, as plex.tv listed it. Empty for another
     *  server, or an address not in the list. */
    private val plexRoute: String
        get() {
            val cfg = persisted.serverConfig
            if (cfg == null || cfg.kind != ServerKind.plex || server?.kind != ServerKind.plex) return ""
            val a = cfg.addresses?.firstOrNull { it.url == cfg.baseURL } ?: return ""
            return if (a.relay == true) " · Relay" else if (a.local) " · Local" else " · Remote"
        }

    fun isHidden(channelID: String): Boolean = profile.hiddenChannelIDs.contains(channelID)
    fun isFavorite(channelID: String): Boolean = profile.favoriteChannelIDs.contains(channelID)
    fun channel(id: String): Channel? = channels.firstOrNull { it.id == id }
    /** Channels in the lineup: not hidden for this profile, and in the current guide (All / Movies / TV Shows / Favorites). */
    val visibleChannels: List<Channel>
        get() = channels.filter {
            !isHidden(it.id) && when (guideFilter) {
                GuideFilter.all -> true; GuideFilter.movies -> it.isMovies; GuideFilter.tv -> !it.isMovies; GuideFilter.favorites -> isFavorite(it.id)
            }
        }
    val guideFilter: GuideFilter get() = persisted.guideFilter
    /** The Favorites guide with nothing starred (or every star hidden): the guide's empty state says how to add one. */
    val noFavorites: Boolean get() = guideFilter == GuideFilter.favorites && channels.isNotEmpty() && visibleChannels.isEmpty()
    /** Switch guides (Options › Guide / Movies / TV Shows / Favorites, or the portrait guide's title menu): restarts the
     *  drift from the top of the new lineup. */
    fun setGuideFilter(f: GuideFilter) {
        persisted = persisted.copy(guideFilter = f); save()
        guideReset()
        overlay = null; focusIndex = 0
        if (screen != Screen.guide) go(Screen.guide)
    }

    /** Guide row pitch and viewport: the design handoff's PITCH / VIEW per theme (Late Show 100 / 424, Midnight Movie 108 / 432). */
    val rowPitch: Float get() = if (theme.id == ThemeID.MIDNIGHT) 108f else 100f
    val gridHeight: Float get() = if (theme.id == ThemeID.MIDNIGHT) 432f else 424f

    /** Guide window start: now floored to the half hour, plus `offset` pages. */
    fun windowStart(at: Instant, offset: Int? = null): Instant {
        val block = GuideGenerator.blockLength
        val floored = floor(at.epochSecond / block) * block   // the epoch is on a half-hour boundary, like the reference date
        return Instant.ofEpochSecond((floored + (offset ?: windowOffset) * block).toLong())
    }

    /** One channel's lineup for the day containing `day`, memoized. */
    // ponytail: no warm; the first guide frame after a rebuild computes the lineup-day on the main thread. Add an
    // off-thread warm of today and tomorrow in rebuildChannelsAsync if it stalls on a TV.
    fun daySlots(channel: Channel, day: Instant): List<Slot> {
        val d = startOfDay(day)
        val all = dayCache.getOrPut(d.epochSecond) { HashMap(GuideGenerator.schedule(channels, d)) }
        return all.getOrPut(channel.id) { GuideGenerator.schedule(channel, d) }   // a channel outside the lineup: on its own
    }
    /** Slots intersecting [from, to], spanning days; memoized per day. */
    fun slots(channel: Channel, from: Instant, to: Instant): List<Slot> {
        val out = ArrayList<Slot>()
        var day = startOfDay(from)
        while (day < to) {
            out += daySlots(channel, day)
            day = day.atZone(ZoneId.systemDefault()).toLocalDate().plusDays(1).atStartOfDay(ZoneId.systemDefault()).toInstant()
        }
        return out.filter { it.end > from && it.start < to }
    }
    fun slotOnAir(channel: Channel, at: Instant): Slot? = daySlots(channel, at).firstOrNull { it.start <= at && at < it.end }
    fun slot(channel: Channel, startingAt: Instant): Slot? =
        daySlots(channel, startingAt).firstOrNull { abs(it.start.toEpochMilli() - startingAt.toEpochMilli()) < 1000 }
    fun status(slot: Slot, at: Instant): ProgramStatus = GuideGenerator.status(slot, at)
    fun program(key: ProgramKey): ChannelSlot? {
        val ch = channel(key.channelID) ?: return null
        val slot = slot(ch, key.start) ?: return null
        return ChannelSlot(ch, slot)
    }
    fun key(channel: Channel, slot: Slot) = ProgramKey(channel.id, slot.start)

    // MARK: Timers / toast

    fun later(key: String, seconds: Double, action: () -> Unit) {
        timers[key]?.cancel()
        timers[key] = scope.launch {
            delay((seconds * 1000).toLong())
            action()
        }
    }
    fun cancelTimer(key: String) { timers.remove(key)?.cancel() }

    fun toast(message: String) {
        toast = Toast(message, (toast?.n ?: 0) + 1)
        later("toast", seconds = 3.2) { toast = null }
    }

    // MARK: Navigation

    fun go(to: Screen) {
        if (screen == Screen.guide && to != Screen.guide) guidePark()
        if (screen == Screen.link && to != Screen.link) linkTask?.cancel()   // a PIN / Quick Connect poll never outlives its screen
        if (screen == Screen.login && to != Screen.login) password = ""   // typed passwords don't wait around in memory
        authSerial += 1; authBusy = false                                   // a sign-in step in flight belongs to the screen being left
        if (to != Screen.libraries && to != Screen.building) librariesOrigin = null   // Settings' re-pick ends off them
        cancelTimer("banner"); closeEntry(); sleep = null   // silently: a sign-out's own toast stays
        screen = to; overlay = null; focusIndex = 0; editingField = null; fullScreen = false; deleteArmed = null
        if (to == Screen.link) startLink()
        if (to == Screen.building) startBuild()
        if (to == Screen.address && foundServers.isEmpty()) startDiscovery()
    }

    fun closeOverlay() {
        overlay = null; focusIndex = 0
        // Portrait has no held guide: one held in landscape before the overlay opened is let go (it would take Back).
        if (screen == Screen.guide && remoteHeld) { if (portrait) guideRelease() else guideBump() }
    }

    fun openOptions() { cancelTimer("idle"); closeEntry(); overlay = Overlay.options; focusIndex = 1 }
    fun openInfo(key: ProgramKey) { cancelTimer("idle"); cancelTimer("banner"); closeEntry(); overlay = Overlay.info(key); focusIndex = 0 }

    /** Someone is there: Auto off starts its 4 hours again (`autoOffCheck`). */
    fun noteInput() { lastInput = Instant.now() }

    /** Dispatch a remote press to whichever overlay/screen owns the remote right now. */
    fun press(cmd: RemoteCommand) {
        noteInput()
        if (overlay == null && pressEntry(cmd)) return
        when (overlay) {
            Overlay.options -> return pressOptions(cmd)
            is Overlay.info -> return pressInfo(cmd)
            Overlay.newChannel -> return pressNewChannel(cmd)
            Overlay.makeChannel -> return pressMakeChannel(cmd)
            null -> {}
        }
        when (screen) {
            Screen.welcome -> pressWelcome(cmd)
            Screen.address -> pressAddress(cmd)
            Screen.link -> pressLink(cmd)
            Screen.login -> pressLogin(cmd)
            Screen.libraries -> pressLibraries(cmd)
            Screen.building -> pressBuilding(cmd)
            Screen.profiles -> pressProfiles(cmd)
            Screen.guide -> pressGuide(cmd)
            Screen.watch -> pressWatch(cmd)
            Screen.channels -> pressChannels(cmd)
            Screen.settings -> pressSettings(cmd)
            Screen.search -> pressSearch(cmd)
        }
    }

    /** A page up or down (RemoteCapture's `onHold`: Up / Down held), after the press's own row. Only the held guide and
     *  the Channels list page: the player's Up / Down change channels, and the rest, the editor's fields too, are short. */
    fun page(cmd: RemoteCommand) {
        noteInput()
        if (overlay != null || editingField != null || portrait || (cmd != RemoteCommand.up && cmd != RemoteCommand.down)) return
        val d = if (cmd == RemoteCommand.down) 1 else -1
        if (screen == Screen.guide) guidePage(d)
        else if (screen == Screen.channels && channelColumn == 0) channelMove(7 * d)   // 8 rows in view, less one
    }

    /** Move `focusIndex` within 0 until count for up/down (or left/right when horizontal). Returns true if consumed. */
    fun step(cmd: RemoteCommand, count: Int, horizontal: Boolean = false): Boolean {
        val dec = if (horizontal) RemoteCommand.left else RemoteCommand.up
        val inc = if (horizontal) RemoteCommand.right else RemoteCommand.down
        if (cmd != dec && cmd != inc) return false
        focusIndex = max(0, min(count - 1, focusIndex + (if (cmd == inc) 1 else -1)))
        return true
    }

    /** Edit the current profile: `updateProfile { it.copy(name = n) }` (the Swift `{ $0.name = n }`). Saves. */
    fun updateProfile(change: (Profile) -> Profile) {
        val i = persisted.profiles.indexOfFirst { it.id == persisted.currentProfileID }
        if (i < 0) return
        persisted = persisted.copy(profiles = persisted.profiles.toMutableList().also { it[i] = change(it[i]) }); save()
    }

    fun switchProfile(id: String) {
        if (screen == Screen.guide) guideReset()
        persisted = persisted.copy(currentProfileID = id); save()
    }

    // MARK: Guide core (shared with watch/overlays; the drift itself lives in AppModelGuide)

    /** Leaving the guide (or letting go of the remote, `guideRelease`): remember where the drift was so it resumes from
     *  there. A held focus snaps to what's on now on its channel unless it's in the first window, the one the guide comes
     *  back to (a focus paged ahead would describe a program hours away, with no cell lit). */
    fun guidePark() {
        cancelTimer("idle")
        guideScroll.resumeOffset = if (remoteHeld) wrap(guideScroll.pos) else guideDriftOffset()
        val now = Instant.now(); val ws0 = windowStart(now, offset = 0)
        if (remoteHeld) guideKey(now)?.let { k ->
            program(k)?.let { pr -> focused = if (pr.slot.start < ws0.plusSeconds(windowSpan) && pr.slot.end > ws0) k else cellAt(pr.channel, now, ws0) }
        }
        remoteHeld = false; windowOffset = 0
    }

    /** Profile change: start the guide over from the top. */
    fun guideReset() {
        cancelTimer("idle")
        guideScroll = GuideScroll()
        remoteHeld = false; windowOffset = 0; focused = null
    }

    /** The cell on `channel` nearest `time` inside the window starting at `windowStart`. */
    fun cellAt(channel: Channel, time: Instant, windowStart: Instant): ProgramKey? {
        val we = windowStart.plusSeconds(windowSpan)
        val vis = slots(channel, windowStart, we)
        val pick = vis.firstOrNull { it.start <= time && time < it.end }
            ?: vis.minByOrNull { abs(it.start.toEpochMilli() - time.toEpochMilli()) }
            ?: slotOnAir(channel, time)
        return pick?.let { key(channel, it) }
    }

    /** The focused cell, falling back to what's airing now on the first visible channel. */
    fun guideKey(at: Instant = Instant.now()): ProgramKey? {
        val k = focused
        val p = k?.let { program(it) }
        if (k != null && p != null && visibleChannels.any { it.id == p.channel.id }) {
            if (remoteHeld || p.slot.end > at) return k
            // Drifting and the focused program is over: follow the channel to what's on now (no mutation: this runs in view bodies).
            cellAt(p.channel, at, windowStart(at, offset = 0))?.let { return it }
        }
        val ch = visibleChannels.firstOrNull() ?: return null
        return cellAt(ch, at, windowStart(at, offset = 0))
    }

    // MARK: Tune / watch core

    /** Start watching `channelID`. `.live` joins in progress (unless the setting says start over and `force` is false);
     *  `.start` plays the slot beginning at `programStart` from its beginning. */
    fun tune(channelID: String, mode: Playback.Mode, programStart: Instant? = null, force: Boolean = false) {
        val ch = channel(channelID) ?: return
        noteInput()
        val now = Instant.now()
        val onAir = slotOnAir(ch, now)
        val pb = if (mode == Playback.Mode.start && programStart != null) {
            Playback(channelID, Playback.Mode.start, programStart, slot = slot(ch, programStart))
        } else if ((ch.definition.tuneMode ?: settings.tuneMode) == TuneMode.start && !force && onAir != null) {
            Playback(channelID, Playback.Mode.start, onAir.start, slot = onAir)
        } else {
            Playback(channelID, Playback.Mode.live, onAir?.start ?: now, slot = onAir)
        }.let { p ->
            p.copy(tracks = playback?.tracks?.takeIf { it.itemID == p.slot?.item?.id },   // Start over / Back to live keep it; another program drops it
                   fromStart = p.mode == Playback.Mode.start)   // both .start cases above play from the slot's beginning
        }
        if (pb.fromStart) reportedSlot = null   // a viewing of its own: its own progress report
        standBy = null; retriedSlot = null
        if (screen == Screen.guide) guidePark()
        cancelTimer("seek")   // a skip's pending reload must not load the channel we just left
        closeEntry()          // nor a typed number tune over a tap's channel
        val same = screen == Screen.watch && playback?.channelID == channelID
        val fromPlayer = screen == Screen.watch
        // Start over (the banner's, a break's "Watch again", Program info's, the guide's Play): the tape rewinds instead of
        // the static and the ident card, from where the program on screen was, or from the guide, from where its broadcast
        // is (none before it airs).
        val was = if (same && mode == Playback.Mode.start) watchInfo() else null
        val aired = if (!same && mode == Playback.Mode.start && programStart != null) now.secondsSince(programStart) else 0.0
        rewind = if (was != null && was.slot.start == programStart && was.position >= 1) Rewind(min(was.position, was.slot.item.runtime), now)
            else if (aired >= 1) pb.slot?.let { Rewind(min(aired, it.item.runtime), now) }
            else null
        if (rewind != null) later("rewind", Rewind.length) { rewind = null }
        val prev = playback?.channelID
        if (prev != null && prev != channelID) { persisted = persisted.copy(lastChannelID = prev); save() }
        screen = Screen.watch; overlay = null; focusIndex = 0; deleteArmed = null
        playback = pb
        // Now, not when WatchScreen next runs: TalkBack's line is built a frame before that, and a flip from one break
        // to another would name the last channel's trailer.
        trailerOnAir = null
        pictureRuns = false   // at once: the player can take seconds to come up (a launch into a channel)
        followEndOfProgram()
        tunes += 1
        // The banner shows on a change of channel in the player (a typed number: `commitEntry`). Picked in the guide, Search
        // or Program info, the viewer has just read what it is, so none (OK brings it up). In a break the card says it all.
        bannerVisible = fromPlayer && watchInfo()?.isBreak != true; bannerFocus = -1; trackMenu = null
        if (!same) { if (rewind == null) { flips += 1; identSerial += 1 } else flips = 0 }
        bannerLater()
    }

    /** The selection to request for item `itemID`: the per-program override if the banner set one for that item, else
     *  the Settings preferences matched against the item's tracks (see `TrackSelection.preferred`). A later program on
     *  the same channel never inherits the override (its stream indices belong to another file). */
    fun trackSelection(tracks: List<MediaTrack>, itemID: String): TrackSelection {
        playback?.tracks?.takeIf { it.itemID == itemID }?.let { return it.selection }
        return settingsTracks(tracks)
    }

    /** What the Settings choose for `tracks`; `pickedAudio`: with the audio the viewer picked in the banner. */
    fun settingsTracks(tracks: List<MediaTrack>, pickedAudio: String? = null): TrackSelection =
        TrackSelection.preferred(tracks, server?.kind, settings.audioLanguage, settings.subtitleMode,
                                 settings.subtitleLanguage ?: deviceLanguage, deviceLanguages,
                                 captions = captionsAlwaysOn, audioDescription = audioDescriptions, pickedAudio = pickedAudio).copy(bySettings = true)

    val lastChannel: Channel?
        get() {
            val id = persisted.lastChannelID ?: return null
            val ch = channel(id) ?: return null
            return if (isHidden(id)) null else ch
        }

    /** Back to the guide, drifting from the channel that was on. */
    fun toGuide(from: String) {
        val list = visibleChannels
        val i = list.indexOfFirst { it.id == from }
        if (i >= 0) {
            guideScroll.resumeOffset = wrap((i - 1) * rowPitch)
            val now = Instant.now()
            focused = cellAt(list[i], now, windowStart(now, offset = 0))
        } else focused = null
        cancelTimer("banner"); closeEntry()
        if (sleep != null) { sleep = null; toast("Sleep timer off.") }   // the guide's preview keeps the TV awake
        screen = Screen.guide; overlay = null; focusIndex = 0; editingField = null; fullScreen = false
        windowOffset = 0; remoteHeld = false; bannerVisible = false; bannerFocus = -1; trackMenu = null; rewind = null
        stopWatch(); previewNow = Instant.now()
    }

    /** Stops the player's stream: the way back to the guide, and the player going away (which then finds this one).
     *  The player's next load lets go of it once it has landed. The progress report ends beside it, on its own chain:
     *  the guide's preview waits for the stream's stop alone. */
    fun stopWatch() {
        endReport(force = true); standBy = null
        if (watchStop != null) return
        val server = server ?: return
        watchStop = scope.launch { server.stopPlayback("watch") }
    }

    // MARK: Channels

    fun applyTuneOverride() {
        val n = tuneOverride ?: return
        if (screen != Screen.guide) return
        val ch = channels.firstOrNull { it.number == n } ?: return
        tuneOverride = null; tune(ch.id, Playback.Mode.live)
    }

    /** Automatic channels from the library + user edits + custom channels, resolved and sorted by number off the main
     *  thread: a library refresh evaluates every rule chip against thousands of items. */
    suspend fun rebuildChannelsAsync() {
        rebuildGen += 1; val gen = rebuildGen   // a newer rebuild (a full load landing mid-way) must not be overwritten
        val day = startOfDay(Instant.now())
        var r = resolveChannels(library, freshItems, persisted.channelEdits, persisted.customChannels, lists, autoLists.orEmpty())
        if (gen != rebuildGen) return
        if (migrateGenreIDs(r)) r = resolveChannels(library, freshItems, persisted.channelEdits, persisted.customChannels, lists, autoLists.orEmpty())
        if (gen != rebuildGen) return
        // A channel that leaves the lineup takes its program along (`watchInfo`): while it is watched the old lineup
        // stays, and the guide makes the new one (`dayTurned`).
        val on = if (screen == Screen.watch) playback?.channelID else null
        if (on != null && channel(on) != null && r.channels.none { it.id == on }) { lineupDay = Instant.EPOCH; return }
        autoDefinitions = r.auto; channels = r.channels; lineupDay = day
        if (screen == Screen.guide) holdForLaunch()   // the lineup came in under the guide's loader
    }

    /** The guide's clock: the lineup is made for a day (`ChannelBuilder.automaticChannels`), so it is made again once that
     *  is over. While a program is on it waits for the guide, as `rebuildChannelsAsync` does. */
    fun dayTurned(now: Instant) {
        val day = lineupDay ?: return
        if (day == startOfDay(now)) return
        lineupDay = null
        scope.launch { rebuildChannelsAsync() }
    }

    /** Carry hidden flags and edits across a genre shelf's split into films + TV or merge back (GenreIDMigration).
     *  Returns true when an edit moved, so the lineup must re-resolve. */
    fun migrateGenreIDs(r: Resolved): Boolean {
        // Hidden sets, then favorite sets: the migration treats every set alike.
        val n = persisted.profiles.size
        val sets = (persisted.profiles.map { it.hiddenChannelIDs } + persisted.profiles.map { it.favoriteChannelIDs }).toMutableList()
        val edits = persisted.channelEdits.toMutableMap()
        val sizes = HashMap<String, Int>()
        for (c in r.channels) sizes[c.id] = max(sizes[c.id] ?: 0, c.items.size)
        val m = GenreIDMigration.migrate(r.auto.map { it.id }, sizes, sets, edits)
        if (!m.changed) return false
        persisted = persisted.copy(
            profiles = persisted.profiles.mapIndexed { i, p -> p.copy(hiddenChannelIDs = sets[i], favoriteChannelIDs = sets[n + i]) },
            channelEdits = edits.toMap(),
        )
        save()
        return m.editMoved
    }

    /** Replace (or insert) one channel from its definition: one library filter instead of one per definition. */
    private fun splice(d: ChannelDefinition) {
        val one = if (d.id == Channel.scrambledID) listOf(scrambled(persisted.channelEdits[d.id])) else ChannelBuilder.channels(listOf(d), library + freshItems, lists = lists)
        channels = (channels.filter { it.id != d.id } + one).sortedWith(byNumber)
    }

    /** Edit one field of a channel (automatic → recorded as an edit; custom → written into its definition).
     *  Copy-lambda: `updateChannel(id) { it.copy(name = n) }` (the Swift `{ $0.name = n }`). */
    fun updateChannel(id: String, change: (ChannelDefinition) -> ChannelDefinition) {
        val i = persisted.customChannels.indexOfFirst { it.id == id }
        if (i >= 0) {
            persisted = persisted.copy(customChannels = persisted.customChannels.toMutableList().also { it[i] = change(it[i]) })
        } else {
            val ch = channel(id)
            if (ch != null) {
                val d = change(ch.definition)
                val e = (persisted.channelEdits[id] ?: ChannelEdit()).recording(d, was = ch.definition)
                persisted = persisted.copy(channelEdits = persisted.channelEdits + (id to e))
                save(); splice(d); return
            }
        }
        save()
        persisted.customChannels.firstOrNull { it.id == id }?.let { splice(it) }
    }

    fun resetChannel(id: String) {
        persisted = persisted.copy(channelEdits = persisted.channelEdits - id); save()
        // Channel 99 is no automatic definition: it goes back to its own.
        (if (id == Channel.scrambledID) Channel.scrambled.definition else autoDefinitions.firstOrNull { it.id == id })?.let { splice(it) }
    }
    fun deleteCustomChannel(id: String) {
        persisted = persisted.copy(customChannels = persisted.customChannels.filter { it.id != id }); save()
        channels = channels.filter { it.id != id }
    }
    fun addCustomChannel(d: ChannelDefinition) {
        persisted = persisted.copy(customChannels = persisted.customChannels + d); save(); splice(d)
    }
    fun setHidden(id: String, hidden: Boolean) {
        updateProfile { it.copy(hiddenChannelIDs = if (hidden) it.hiddenChannelIDs + id else it.hiddenChannelIDs - id) }
    }
    fun setFavorite(id: String, on: Boolean) {
        updateProfile { it.copy(favoriteChannelIDs = if (on) it.favoriteChannelIDs + id else it.favoriteChannelIDs - id) }
    }
    /** The movie whose trailer opens a break on `channel` after `slot`. Deterministic (channel + slot start) so the guide's
     *  preview window and the player agree. Whether the server actually has a trailer for it is only known at playback. */
    fun breakTrailerCandidate(channel: Channel, slot: Slot): MediaItem? = breakTrailerCandidates(channel, slot, limit = 1).firstOrNull()

    /** Whether a break after `slot` on `channel` tries trailers: trailer breaks on, and a film to try. If not it is the
     *  station card, and the guide says Station break (or Break, short of room) where it would say Trailers. */
    fun breakTrails(channel: Channel, slot: Slot): Boolean =
        settings.trailerBreaks && channel.trailerBreaks && breakTrailerCandidate(channel, slot) != null

    /** The films whose trailers fill a break, in turn: that one, then the others (`TrailerTries.candidates`). First the
     *  channel's own films, then the library's: with a rating those have, or any for a channel without films (every TV
     *  channel), though after a program rated PG-13 or below (TV-PG, TV-G) only films rated so too. After a kids' program or
     *  a film for kids only the library's films for kids. The holiday channel stays with its holiday's films while it has
     *  any. None on the demo, which has no trailers: its guide must not name one its player never shows. */
    fun breakTrailerCandidates(channel: Channel, slot: Slot, limit: Int = 16): List<MediaItem> {
        if (server?.kind == ServerKind.demo) return emptyList()
        val own = breakFilms(channel, slot)
        val item = slot.item
        val kids = isKidsProgram(item) || (item.kind == MediaItem.Kind.movie && isKidsFilm(item))
        return TrailerTries.candidates(own, safe = kids, StableHash.fnv1a("${channel.id}|${slot.start.epochSecond}"), limit) {
            if (own.isNotEmpty() && RuleChip.holiday in channel.definition.rule) emptyList()
            else (if (kids) kidsMovies else if (own.isEmpty() && TrailerTries.upTo13(item.contentRating)) moviesTo13 else movies).filter { it.id != item.id }
        }
    }

    /** Made for children, as a break after it counts a program: tagged Children or Kids, rated TV-Y or TV-Y7, or rated
     *  TV-G and a cartoon or tagged Family. (`ChannelBuilder.isForKids` takes that rating or tag alone, so grown-up sitcoms.) */
    private fun isKidsProgram(item: MediaItem): Boolean {
        val r = item.contentRating?.uppercase()
        val g = item.genres.map { it.lowercase() }
        return "children" in g || "kids" in g || r in setOf("TV-Y", "TV-Y7", "TV-Y7-FV") || (r == "TV-G" && ("family" in g || "animation" in g))
    }

    /** A film whose trailer may follow a kids' program: tagged Children, Kids or Family, rated G, TV-G, TV-Y or TV-Y7, or a
     *  cartoon rated PG or TV-PG. Never one for ages 12 and up (`TrailerTries.from12`: PG-13, R, TV-MA, gb/15, au/M); and a
     *  cartoon with no rating, or another country's, needs one of those tags. */
    private fun isKidsFilm(m: MediaItem): Boolean {
        val r = m.contentRating?.uppercase() ?: ""
        val g = m.genres.map { it.lowercase() }.toSet()
        if (TrailerTries.from12(r)) return false
        return g.any { it in setOf("children", "kids", "family") } || r in setOf("G", "TV-G", "TV-Y", "TV-Y7", "TV-Y7-FV")
            || ("animation" in g && r in setOf("PG", "TV-PG"))
    }

    /** The films a break on `channel` after `slot` can trail: the channel's own, but not the one that just played. On the
     *  holiday channel only that day's holiday's, as it airs them (`daySlots` is cached; `Holiday.pick` isn't). */
    fun breakFilms(channel: Channel, slot: Slot): List<MediaItem> =
        (if (RuleChip.holiday in channel.definition.rule) daySlots(channel, slot.start).map { it.item } else channel.items)
            .filter { it.kind == MediaItem.Kind.movie && it.id != slot.item.id }

    /** Lowest unused channel number from 50 up (the prototype's rule for custom channels). */
    val nextFreeNumber: Int
        get() { val used = (channels.map { it.number } + persisted.customChannels.map { it.number }).toSet(); var n = 50; while (n in used) n += 1; return n }

    // MARK: Server / library

    fun connect(server: MediaServer, config: ServerConfig, token: String) {
        username = ""; password = ""   // a shared TV mustn't offer the next person this sign-in
        launchLoad = false; signInGood = null   // the new link builds its own library, and has its own sign-in
        Keychain.set(token, "token")
        persisted = persisted.copy(serverConfig = config); save()
        libraryGen += 1; freshItems = emptyList(); lists = emptyMap(); autoLists = null   // the new link reads its own (`loadLibrary`)
        this.server = server
    }

    /** Re-create the server client from the saved config (after a settings change the clients read, e.g. quality). */
    fun rebuildServer() {
        val cfg = persisted.serverConfig ?: return
        val token = Keychain.get("token") ?: (if (cfg.kind == ServerKind.demo) "" else null) ?: return
        server = cfg.makeServer(token, deviceID, settings.maxBitrateKbps)
    }

    /** The saved Plex address stopped answering: a new DHCP lease, a moved box, a new public IP. Try the other
     *  addresses plex.tv listed at sign-in (`probeable`), then ask plex.tv afresh with the account token, and switch to
     *  whichever answers as this server (its /identity must match the machineIdentifier). Returns true when the address
     *  changed, so the caller can retry once. At most one search a minute, so a server that is simply off isn't hammered. */
    suspend fun recoverPlexAddress(): Boolean {
        val cfg = persisted.serverConfig ?: return false
        val id = cfg.machineID
        if (cfg.kind != ServerKind.plex || id == null) return false
        if (lastPlexRecovery?.let { Instant.now().toEpochMilli() - it.toEpochMilli() <= 60_000 } == true) return false
        lastPlexRecovery = Instant.now()
        var url: String? = null
        var addresses = cfg.addresses
        var token: String? = null
        val a = cfg.addresses
        if (a != null && a.size > 1) url = PlexAuth.bestAddress(probeable(a, machineID = id), id, deviceID)
        if (url == null || url == cfg.baseURL) {
            val account = Keychain.get("plexAccount")
            val s = account?.let { runCatchingNonCancel { PlexAuth.servers(it, deviceID, only = id).firstOrNull() } }
            if (s != null) {
                url = s.baseURL; addresses = if (s.addresses.isEmpty()) addresses else s.addresses; token = s.accessToken
            }
        }
        if (url == null || url == cfg.baseURL || persisted.serverConfig?.machineID != id) return false   // still the same link
        if (backgrounded && !Platform.isTV) {
            // Away: no client until the way back, whose pick probes plex.tv's fresh list; the next failure may search again.
            persisted = persisted.copy(serverConfig = persisted.serverConfig?.copy(addresses = addresses)); save()
            token?.let { Keychain.set(it, "token") }
            lastPlexRecovery = null
            return false
        }
        persisted = persisted.copy(serverConfig = persisted.serverConfig?.copy(baseURL = url, addresses = addresses)); save()
        token?.let { Keychain.set(it, "token") }
        rebuildServer()
        return true
    }

    /** Phones and tablets move between networks: use whichever of the Plex server's addresses answers best right now
     *  (the LAN one at home, the public one away). Launch, return to the app, the Libraries screen and a network change
     *  while open (`networkChanged`) call this off TV; TV keeps the linked address. A plain-http link with nothing verified
     *  to move to drops the server (no token goes to it) until a later pick verifies an address again. Returns true when
     *  the address moved or the server was dropped or came back. */
    suspend fun pickPlexAddress(): Boolean {
        val cfg = persisted.serverConfig ?: return false
        val addresses = cfg.addresses ?: return false
        val id = cfg.machineID ?: return false
        val http = cfg.baseURL.startsWith("http://")
        if (addresses.size <= 1 && !http) return false
        val gen = ++pickGen
        val url = PlexAuth.bestAddress(probeable(addresses, machineID = id), id, deviceID)
        // A newer pick started meanwhile (it knows the newer network), the app left (the return picks again before anything
        // reloads: rebuilt now, a dropped plain-http link would carry the token on whatever network that return is on), or
        // the link changed.
        if (gen != pickGen || backgrounded || persisted.serverConfig?.machineID != id) return false
        if (url == null) {
            // The guide's empty state and the player's card say why; every load bails on a null server.
            if (!http) return false
            val had = server != null
            server = null; libraryLoading = false; libraryError = "Could not connect to the server."
            return had
        }
        if (url == persisted.serverConfig?.baseURL && server != null) return false   // still the same link
        val revived = server == null
        persisted = persisted.copy(serverConfig = persisted.serverConfig?.copy(baseURL = url)); save()
        rebuildServer()
        // The launch's own loads, held for this pick whatever the screen (not awaited: a Libraries fetch waits on the pick).
        if (revived && launchLoad) {
            launchLoad = false
            // Building's own load gave up on the dropped client: run it again (forced, with its reveal).
            if (screen == Screen.building) startBuild() else scope.launch { loadLibrary(); checkRecentlyAdded() }
        }
        else if (revived && library.isEmpty() && screen == Screen.guide) loadLibrary()   // the guide never loaded: nothing else loads it
        // The Libraries screen's fetch found no client: load its list now, busy at once and not awaited (the caller's reload
        // goes on). Its own fetch's pick runs busy, so no loop.
        if (revived && screen == Screen.libraries && !authBusy && authError != null) scope.launch(start = CoroutineStart.UNDISPATCHED) { fetchLibraries() }
        return true
    }

    /** The device is on another network (`id`: which one, null offline) while the app is open (MainActivity's
     *  default-network callback, off TV). Offline there's nothing to pick; in the background the return picks. A
     *  second's wait folds a burst of reports into one. */
    fun pathChanged(id: String?) {
        val last = network
        network = id ?: ""
        if (last == null) return   // the first report is the network the app started on
        if (id == null) { cancelTimer("network"); return }
        if (id == last || backgrounded) return
        later("network", 1.0) { scope.launch { networkChanged() } }
    }

    /** Pick the Plex address again, and if it moved (or the server was dropped or came back), reload what's on screen
     *  there: a movie tapped while the old address was still set retries at the new one. Network changes and the
     *  return to the app call this off TV. */
    suspend fun networkChanged() {
        if (!pickPlexAddress() || backgrounded) return   // hidden meanwhile: the return reloads
        foregroundSerial += 1
        if (screen == Screen.watch) tunes += 1
    }

    /** The addresses worth probing. Off TV a plain-http one counts only while plex.tv says this device is on the server's
     *  network: on a café's or hotel's LAN whoever answers at that private IP could pose as the server and read the token
     *  in the clear. A TV doesn't move networks, so it keeps them all. */
    private suspend fun probeable(addresses: List<PlexAddress>, machineID: String): List<PlexAddress> {
        if (Platform.isTV || addresses.none { it.url.startsWith("http://") }) return addresses
        val home = PlexAuth.onServerNetwork(machineID, Keychain.get("plexAccount"), deviceID)
        return if (home) addresses else addresses.filter { !it.url.startsWith("http://") }
    }

    fun signOut() {
        libraryGen += 1; launchLoad = false
        Keychain.delete("token"); Keychain.delete("plexAccount")
        persisted = persisted.copy(serverConfig = null, selectedLibraryIDs = null); save()
        server = null; library = emptyList(); channels = emptyList(); librarySections = emptyList(); freshItems = emptyList(); libraryLoading = false
        username = ""; password = ""; pendingToken = null; foundServers = emptyList()   // the plex.tv token and server tokens too
        LibraryCache.clear(); ListCache.clear(); lists = emptyMap(); autoLists = null
        RemoteImages.cache.evictAll()   // artwork fetched with the old token (memory only; nothing of it is on disk)
        go(Screen.welcome)
    }

    /** Load the library: cached index first (instant launch), then refresh from the server unless the cache is under
     *  six hours old (`force` skips that gate: Settings › Rebuild, a changed library selection). A newer load, sign-out
     *  or connect supersedes this one at every suspension (generation counter), so a slow refresh can't write stale data. */
    suspend fun loadLibrary(refresh: Boolean = true, force: Boolean = false, retried: Boolean = false) {
        try { loadLibraryOnce(refresh, force, retried) }
        catch (e: CancellationException) { libraryLoading = false; throw e }   // Back on the Building screen: not a server error
    }

    private suspend fun loadLibraryOnce(refresh: Boolean, force: Boolean, retried: Boolean) {
        val server = server ?: run { libraryLoading = false; return }   // dropped (pickPlexAddress): Building must not spin
        libraryGen += 1; val gen = libraryGen
        val link = persisted.serverConfig?.link ?: ""
        if (autoLists == null) ListCache.load(link)?.let { lists = it.first; autoLists = it.second }
        if (library.isEmpty()) {
            val cached = LibraryCache.load(link)
            if (cached != null) {
                if (gen != libraryGen) return
                library = cached; rebuildChannelsAsync(); applyTuneOverride()
                if (gen != libraryGen) return
            }
        }
        if (!refresh) return
        // Lists never read (the first launch of a build that airs them, or their file purged with the cache), or a list
        // channel with nothing in the table: load at once.
        val listMissing = autoLists == null || persisted.customChannels.any { d -> d.listID?.let { it !in lists } == true }
        val age = LibraryCache.age
        if (!force && !listMissing && library.isNotEmpty() && age != null && age < 6 * 3600) { libraryLoading = false; return }   // init set it
        libraryLoading = true; libraryError = null
        try {
            val sections = server.libraries()
            if (gen != libraryGen) return
            librarySections = sections.filter { it.itemCount != 0 }   // as fetchLibraries lists them: the Libraries screen may be up
            val last = Duplicates.lastResort(sections)   // a 4K copy plays only if there's no other
            // null is every library, which Emby and Jellyfin load in one query that names none: with a 4K library to put
            // last, ask library by library (the ones listed), so each copy says where it's from.
            val chosen = persisted.selectedLibraryIDs?.let { ids -> sections.filter { ids.contains(it.id) } } ?: (if (last.isEmpty()) null else librarySections)
            val items = merged(server.libraryItems(chosen), last)
            if (gen != libraryGen) return
            library = items; freshItems = emptyList()   // a full load has everything the open-the-app check found
            // Awaited, not detached: keeps ordering with signOut() → clear(). NonCancellable: Back on Building cancels this
            // load, but the write on the IO thread runs on regardless, so the check below must still run after it.
            // The lists are read again and the channels rebuilt in the same block, so the new library never sits beside
            // the old lineup. ponytail: Back lets those reads run on (a request or two a list, 4 at a time) until the next
            // load; stop them at Back if a server with many lists makes that slow.
            val superseded = withContext(NonCancellable) {
                LibraryCache.save(library, link)
                if (gen != libraryGen) {
                    // Signed out or switched servers while it saved: that file belongs to no current link, so it goes.
                    if (persisted.serverConfig?.link != link) LibraryCache.clear()
                    true
                } else {
                    refreshLists(server, link, chosen, gen)
                    if (gen != libraryGen) true else { rebuildChannelsAsync(); applyTuneOverride(); false }
                }
            }
            if (superseded) return
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (gen != libraryGen) return
            if (!retried && isUnreachable(e) && recoverPlexAddress()) {   // the server moved: try once at its new address
                loadLibrary(force = true, retried = true); return
            }
            val line = serverFailed(e)
            if (e is MediaServerError.unauthorized) {   // the line waits for the check: the sign-in may be renewed, or over
                signInCheck?.join()
                if (gen != libraryGen) return
                if (!inUse(server)) { loadLibrary(force = true, retried = true); return }
            }
            libraryError = line
            if (channels.isNotEmpty()) toast(line)   // the cache is on screen, so the guide's empty-state line never shows
        }
        libraryLoading = false
    }

    /** With a full load: which of the server's playlists and collections are channels by themselves (`autoLists`), and what
     *  each one on the air holds now. Only a list this server lists is read: a channel made on another server (signed out,
     *  then into this one) keeps that server's id, which here could name any list, season or folder. A list that fails keeps
     *  what it had, and so does a channel the viewer made when nothing left of its list can air; one with nothing yet gets an
     *  empty row, so it is read again at the next full load and not at every launch (`listMissing`). One that no channel airs
     *  any more is forgotten. A list the viewer made a channel of gets no second one. */
    private suspend fun refreshLists(server: MediaServer, link: String, sections: List<LibrarySection>?, gen: Int) {
        val read = HashMap<String, List<String>>(); val auto = ArrayList<RuleChip>()
        for (kind in listOf(ChannelBuilder.CandidateKind.playlist, ChannelBuilder.CandidateKind.collection)) {
            fun ofKind(chip: RuleChip) = if (kind == ChannelBuilder.CandidateKind.playlist) chip is RuleChip.playlist else chip is RuleChip.collection
            val found = runCatchingNonCancel { server.lists(kind, sections) }
            if (gen != libraryGen) return
            if (found == null) { auto += autoLists.orEmpty().filter(::ofKind); continue }
            // ponytail: a list of the same kind with the same id on the new server passes for the old one; a link kept with
            // each list channel would tell them apart.
            val made = persisted.customChannels.flatMap { it.rule }.filter(::ofKind).mapNotNull { it.listID }.toSet()
            val picks = ChannelBuilder.biggest(found)
            val ids = picks.mapNotNull { it.id }.toSet() + found.mapNotNull { it.id }.filter { it in made }
            val inFlight = Semaphore(4)
            val held = coroutineScope {
                ids.map { id -> async { id to inFlight.withPermit { if (gen == libraryGen) runCatchingNonCancel { server.members(id, kind) } else null } } }.awaitAll()
            }
            val rows = listed(held.mapNotNull { (id, members) -> members?.let { id to it } }.toMap(), library)
            if (gen != libraryGen) return
            read += rows.filterValues { it.isNotEmpty() }
            auto += ChannelBuilder.automaticLists(kind, picks, lists + rows)
        }
        // Merged, not replaced: a channel made while this read keeps its row.
        val made = persisted.customChannels.mapNotNull { it.listID }.toSet()
        autoLists = auto.filter { it.listID !in made }
        val rows = lists + read
        lists = (made + auto.mapNotNull { it.listID }).associateWith { rows[it] ?: emptyList() }
        ListCache.save(lists, autoLists, link)
    }

    /** Opening the app (launch, or back from the Home screen): ask the server for what's been added since the last full
     *  load, so Just Added, New Releases and New This Season are current, and the other channels have it from tomorrow.
     *  Best effort and silent: on any error the guide keeps what it has. */
    suspend fun checkRecentlyAdded() {
        val server = server ?: return
        if (library.isEmpty() || libraryLoading || checkingRecent) return
        checkingRecent = true
        val gen = libraryGen
        try {
            if (librarySections.isEmpty()) {   // a launch from the cache never listed them: once, not on every open
                val sections = server.libraries()
                if (gen != libraryGen) return
                librarySections = sections.filter { it.itemCount != 0 }   // as the full load keeps them
            }
            // ponytail: no selection is one Emby/Jellyfin query naming no library, so a new 4K copy and its new twin wait
            // for the next full load to be told apart (library by library would cost requests on every open).
            val chosen = persisted.selectedLibraryIDs?.let { ids -> librarySections.filter { ids.contains(it.id) } }
            // ponytail: the newest 50 movies and 50 episodes per library; a bigger import waits for the next full load.
            val recent = server.recentlyAdded(chosen, limit = 50)
            val found = recent + freshItems   // the finds so far too: a big import pushes them out of the newest 50
            val seen = recent.map { "${it.id}|${Duplicates.key(it) ?: ""}" }
            if (gen != libraryGen || libraryLoading || seen == lastRecent) return
            val known = library.mapTo(HashSet()) { it.id }
            var fresh = emptyList<MediaItem>()
            if (found.any { it.id !in known }) {   // else nothing is new: no merge (it's the whole library)
                // The library first: a copy of a film here isn't new. Among the new, a 4K copy only if there's no other.
                fresh = merged(library + Duplicates.merge(found, Duplicates.lastResort(librarySections))).filter { it.id !in known }
            }
            if (gen != libraryGen || libraryLoading) return
            lastRecent = seen
            if (fresh.map { it.id } == freshItems.map { it.id }) return
            freshItems = fresh
            rebuildChannelsAsync()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
        } finally {
            checkingRecent = false
        }
    }

    /** Every server catch routes here, for one short user-safe line. A server that didn't answer is looked for, and a refusal
     *  has the sign-in checked (`checkSignIn`), both behind the line. */
    fun serverFailed(error: Throwable): String {
        if (isUnreachable(error)) {   // a stream or preview that can't reach the server: look for it, then reload what's on screen
            scope.launch { if (recoverPlexAddress()) { tunes += 1; foregroundSerial += 1 } }
        }
        if (error is MediaServerError.unauthorized) {
            checkSignIn()
            return "${server?.kind?.displayName ?: "The server"} refused this request."
        }
        val line = errorText(error).takeWhile { it !in "\n<{" }
        return line.take(120).trim(' ', ':')
    }

    /** The server refused a request: is it the sign-in, or only that request (`SignInCheck`)? The server is asked for its
     *  libraries, and plex.tv for the sign-in to a Plex server that refuses those too. One check at a time, and none within
     *  a minute of one that found the sign-in good. */
    private fun checkSignIn() {
        if (signInCheck != null || signInGood?.let { Instant.now().toEpochMilli() - it.toEpochMilli() <= 60_000 } == true) return
        val server = server ?: return
        val cfg = persisted.serverConfig ?: return
        signInCheck = scope.launch {
            try {
                val answer = SignInCheck.ask(server)
                var verdict = SignInCheck.verdict(cfg.kind, answer)
                if (verdict == SignInCheck.Verdict.askPlexTV) verdict = SignInCheck.verdict(cfg.kind, answer, plexTV = askPlexTV(cfg, server))
                // Another link by now, or away: a refusal there, or after the way back, asks for itself.
                if (!inUse(server) || backgrounded) return@launch
                when (verdict) {
                    SignInCheck.Verdict.fine -> signInGood = Instant.now()
                    is SignInCheck.Verdict.renew -> {
                        signInGood = Instant.now()
                        Keychain.set(verdict.token, "token"); rebuildServer()
                        tunes += 1; foregroundSerial += 1   // what's on screen loads again
                        if (libraryError != null && !libraryLoading) scope.launch { loadLibrary(force = true) }   // still loading: it waits for this, then runs again itself
                    }
                    SignInCheck.Verdict.signOut -> {
                        val msg = "${cfg.kind.displayName} signed this device out. Sign in again."
                        toast(msg); signOut()
                        libraryError = msg   // Settings › Rebuild says how its load ended
                    }
                    SignInCheck.Verdict.unclear, SignInCheck.Verdict.askPlexTV ->
                        // Refused, yet plex.tv says nothing against the sign-in: another Plex server may have this one's old address.
                        if (answer == SignInCheck.Answer.refused && recoverPlexAddress()) { tunes += 1; foregroundSerial += 1 }
                }
            } finally { signInCheck = null }
        }
    }

    /** plex.tv's word on the sign-in that `client`, a Plex server, refused. A new token is tried at once, at the address in use. */
    private suspend fun askPlexTV(cfg: ServerConfig, client: MediaServer): SignInCheck.PlexTV {
        val id = cfg.machineID ?: return SignInCheck.PlexTV.unclear
        val account = Keychain.get("plexAccount") ?: return SignInCheck.PlexTV.unclear
        return try {
            val token = PlexAuth.currentToken(id, account, deviceID) ?: return SignInCheck.PlexTV.gone
            if (token == (client as? PlexClient)?.token) return SignInCheck.PlexTV.same
            // Another server may have this one's old address by now, or the address was dropped meanwhile: no token goes there.
            val there = PlexAuth.bestAddress(listOf(PlexAddress(cfg.baseURL, local = false)), machineID = id, clientID = deviceID)
            if (there == null || !inUse(client)) return SignInCheck.PlexTV.unclear
            SignInCheck.PlexTV.new(token, SignInCheck.ask(cfg.makeServer(token, deviceID)))
        } catch (e: CancellationException) { throw e
        } catch (e: MediaServerError.unauthorized) { SignInCheck.PlexTV.refused
        } catch (e: Exception) { SignInCheck.PlexTV.unclear }
    }

    /** `client` is still the one the app uses: nobody signed out, and it was not dropped or rebuilt (another server,
     *  address or token). */
    private fun inUse(client: MediaServer): Boolean = server === client

    fun save() = persisted.save()
}

/** JSON cache of the library index so the guide is up before the server answers. Lives in the cache dir (purgeable, like
 *  the Swift Caches). Several MB, read and written off the main thread, an item at a time: a line of JSON for each. As
 *  one document (earlier versions) 17,000 items took 125 MB of the Java heap to write and 64 MB to read, on a heap that
 *  can be 192 MB in all and holds a program's buffer too. A line at a time it is little more than the items themselves,
 *  about 20 MB. */
object LibraryCache {
    private val file: File get() = File(AppModel.cacheDir, "library.jsonl")
    private val tmp: File get() = File(AppModel.cacheDir, "library.jsonl.tmp")
    /** The one-document cache of earlier versions, and the temp file it was written through. They are never read, only
     *  removed: the first load after the update comes from the server, as after any change to what an item holds. */
    private val old: List<File> get() = listOf("library.json", "library.json.tmp").map { File(AppModel.cacheDir, it) }

    /** The file holds the items and the link they came from (`ServerConfig.link`): a save that lands after a sign-out or
     *  a switch to another server is never read back under the new one. */
    suspend fun load(link: String): List<MediaItem>? = withContext(Dispatchers.IO) { read(file, link) }

    suspend fun save(items: List<MediaItem>, link: String) = withContext(Dispatchers.IO) {
        try {
            write(tmp, items, link)
            if (!tmp.renameTo(file)) error("rename failed")
            old.forEach { it.delete() }
            AppModel.defaults.edit().putLong("libraryCachedAt", System.currentTimeMillis()).apply()
        } catch (e: Exception) { Log.w("LibraryCache", "save: $e") }
    }

    /** The first line is the link and how many items follow, so a file cut short between two lines is not taken for a
     *  smaller library. Null with no cache yet, an older schema, another link's or a damaged file: the refresh replaces it. */
    internal fun read(file: File, link: String): List<MediaItem>? = try {
        // One copy of what a show's episodes repeat, as in a load from the server: a third of the memory on a TV library.
        val seen = HashMap<Any, Any>()
        @Suppress("UNCHECKED_CAST") fun <T : Any> one(v: T): T = seen.getOrPut(v) { v } as T
        file.useLines { lines ->
            val line = lines.iterator()
            val head = JSONObject(line.next())
            if (head.getString("link") != link) null
            else line.asSequence().map { MediaItem.fromJson(JSONObject(it)) }.map { m ->
                m.copy(seriesTitle = m.seriesTitle?.let(::one), seriesID = m.seriesID?.let(::one), genres = one(m.genres),
                       artworkPath = m.artworkPath?.let(::one), backdropPath = m.backdropPath?.let(::one),
                       contentRating = m.contentRating?.let(::one), directors = one(m.directors), actors = one(m.actors),
                       libraryID = m.libraryID?.let(::one))
            }.toList().takeIf { it.size == head.getInt("count") }
        }
    } catch (e: Exception) { null }

    internal fun write(file: File, items: List<MediaItem>, link: String) = file.bufferedWriter().use { w ->
        w.write(JSONObject().put("link", link).put("count", items.size).toString())
        for (item in items) { w.write("\n"); w.write(item.toJson().toString()) }   // JSON escapes a line break in a title
    }

    fun clear() {
        file.delete(); tmp.delete(); old.forEach { it.delete() }
        AppModel.defaults.edit().remove("libraryCachedAt").apply()
    }

    /** Seconds since the cache was written (tracked in preferences, not a file timestamp). */
    val age: Double?
        get() = if (AppModel.defaults.contains("libraryCachedAt"))
            (System.currentTimeMillis() - AppModel.defaults.getLong("libraryCachedAt", 0)) / 1000.0 else null
}

/** What each playlist or collection channel airs (`AppModel.lists`) and which are automatic (`autoLists`; a file from an
 *  earlier build has none), in a small file of its own beside the library cache: in the library's, every save would re-encode the whole library and restart its six-hour clock. */
object ListCache {
    private val file: File get() = File(AppModel.cacheDir, "lists.json")

    fun load(link: String): Pair<Map<String, List<String>>, List<RuleChip>?>? = try {
        val o = JSONObject(file.readText())
        if (o.getString("link") != link) null
        else o.getJSONObject("lists").let { l -> l.keys().asSequence().associateWith { l.getJSONArray(it).strings() } } to
            o.optJSONArray("auto")?.let { a -> (0 until a.length()).map { RuleChip.fromJson(a.getJSONObject(it)) } }
    } catch (e: Exception) { null }

    fun save(lists: Map<String, List<String>>, auto: List<RuleChip>?, link: String) {
        val tmp = File(AppModel.cacheDir, "lists.json.tmp")
        try {
            tmp.writeText(JSONObject().put("link", link).put("lists", JSONObject().also { o -> lists.forEach { (k, v) -> o.put(k, JSONArray(v)) } })
                .putOpt("auto", auto?.let { a -> JSONArray(a.map { it.toJson() }) }).toString())
            if (!tmp.renameTo(file)) error("rename failed")
        } catch (e: Exception) { Log.w("ListCache", "save: $e") }
    }

    fun clear() { file.delete() }
}
