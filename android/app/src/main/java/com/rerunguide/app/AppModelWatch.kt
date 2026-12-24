package com.rerunguide.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.rerunguide.core.*
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.Instant
import java.util.Locale
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/** What the picture is showing right now (port of the prototype's wInfo). */
data class WatchInfo(
    val channel: Channel,
    val slot: Slot,
    /** Seconds into the slot. `runtime ≤ position < duration` is the break after the program. */
    val position: Double,
    val live: Boolean,
    /** `position` doesn't move with the clock: paused, or a program started over whose picture doesn't run (`ProgramClock`). */
    val stands: Boolean = false,
    /** What the channel's current schedule airs at `slot.end` (what live rolls into). */
    val next: Slot?,
) {
    val isBreak: Boolean get() = position >= slot.item.runtime

    /** The progress bar: the time into the program ("1:02:15"), the clock time it ends (later while paused), and its fill
     *  over the program's runtime. A break keeps the slot's clock times, filled over the whole slot. */
    fun bar(now: Instant): Triple<String, String, Double> {
        val runtime = slot.item.runtime
        if (isBreak || runtime <= 0) return Triple(Clock.time(slot.start), Clock.time(slot.end), (position / slot.duration).coerceIn(0.0, 1.0))
        val s = position.toInt(); val end = now.plusSeconds(runtime - position)
        return Triple(if (s >= 3600) String.format(Locale.ROOT, "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) else String.format(Locale.ROOT, "%d:%02d", s / 60, s % 60),
            "Ends ${Clock.time(end)} ${Clock.ap(end)}", max(0.0, position / runtime))
    }
}

/** One banner button: the Swift `(label: String, run: () -> Void)` tuple. */
class WatchAction(val label: String, val run: () -> Unit)

/* Watching: banner, channel up/down, last channel, pause/time-shift (port of the prototype's k_watch/wInfo/flip/togglePause/watchActs). */

fun AppModel.watchInfo(at: Instant = Instant.now()): WatchInfo? {
    val pb = playback ?: return null
    val ch = channel(pb.channelID) ?: visibleChannels.firstOrNull() ?: return null
    // The slot tune() snapshotted, unless its channel is gone: a library refresh can move today's schedule and the
    // program must not change under the viewer. Live rolls into the current schedule once the snapshot ends.
    val kept = if (ch.id == pb.channelID) pb.slot else null
    if (pb.mode == Playback.Mode.start) {
        val s = kept ?: slot(ch, pb.programStart) ?: slotOnAir(ch, at) ?: return null
        val clock = clock(pb, s)
        val position = clock.place(at)
        // Caught up: a started-over program that has ended is live again as soon as the clock is past its end too
        // (`watchTick` makes it the playback, and says so, once a program is on). So its break is the channel's
        // own: it ends with the slot and the next program starts on time, however long a pause or a call held this
        // one. Further behind than the break is long, there is none left: it joins what is on. One started before
        // it aired is ahead of the clock: its break runs as long as the slot's first, unless the clock gets to the
        // program's end sooner. A pause holds everything, a break too; a picture that doesn't run holds the program
        // (`clock`).
        if (pb.paused || position < minOf(s.item.runtime, s.duration) || (at < s.itemEnd && position < s.duration))
            return WatchInfo(ch, s, position, live = false, stands = clock.stands, next = slotOnAir(ch, s.end))
    }
    // On air: a kept slot that has not begun (one watched before it aired, live again since) waits its turn.
    val s = kept?.takeIf { it.start <= at && at < it.end } ?: slotOnAir(ch, at) ?: return null
    return WatchInfo(ch, s, at.secondsSince(s.start), live = true, next = slotOnAir(ch, s.end))
}

/** The clock of a program started over, in its slot: it stands while the picture doesn't run (`pictureRuns`), as while it
 *  is paused, so the program waits for a slow server or an outage. Its end is the caught-up rule's. No slot: the
 *  schedule has moved on from under it. */
private fun AppModel.clock(pb: Playback, s: Slot?): ProgramClock =
    ProgramClock(pb.offset, pb.startedAt, pb.paused, runs = pictureRuns, end = s?.let { minOf(it.item.runtime, it.duration) } ?: Double.POSITIVE_INFINITY)

/** WatchScreen: the picture runs from now on, or doesn't. A program started over keeps the place it had until now, one
 *  that has caught up too (`watchTick` has yet to make it live): left as it was, it would be back at its start. */
fun AppModel.pictureTurned(on: Boolean) {
    if (on == pictureRuns) return
    val pb = playback
    if (pb == null || pb.mode != Playback.Mode.start) { pictureRuns = on; return }
    val was = clock(pb, pb.slot)
    val c = was.turn(on, Instant.now())
    playback = pb.copy(offset = c.offset, startedAt = c.since)
    pictureRuns = on
    if (was.stands) followEndOfProgram()   // its end has moved on with the clock
}

fun AppModel.pressWatch(cmd: RemoteCommand) {
    val pb = playback ?: return
    if (answersAutoOff()) return
    if (pb.paused) {   // any press puts the program's art away for another 15 s; Back with it up does only that
        val artUp = pauseArtShown()
        armPauseArt()
        if (artUp && cmd == RemoteCommand.back) return
    }
    if (trackMenu != null && cmd != RemoteCommand.play) { pressTrackMenu(cmd); return }
    when (cmd) {
        // From the banner's buttons Up goes to its progress bar, and Down comes back; otherwise they change channels.
        RemoteCommand.up -> if (bannerVisible && bannerFocus >= 0) { barFocused = true; bannerLater() } else flip(1)
        RemoteCommand.down -> if (bannerVisible && bannerFocus >= 0 && barFocused) { barFocused = false; bannerLater() } else flip(-1)
        // Back hides the banner first (its info alone too); held upright none is drawn, and Back leaves at once. Full
        // screen goes back to portrait Now playing.
        RemoteCommand.back -> if (bannerVisible && !portrait) hideBanner() else if (fullScreen) fullScreen = false else toGuide(pb.channelID)
        // In a break Play/Pause is "watch it again": pausing a break holds nothing. A break that is paused all the same (the
        // sleep timer, headphones pulled, the audio focus lost) goes back to live (`togglePause`).
        RemoteCommand.play -> if (!pb.paused && watchInfo()?.isBreak == true) restartFromBreak() else playPause()
        RemoteCommand.left, RemoteCommand.right, RemoteCommand.select -> {
            if (bannerVisible && bannerFocus >= 0 && barFocused) {   // the progress bar: Left / Right skip, OK is Play/Pause
                if (cmd != RemoteCommand.select) skip(if (cmd == RemoteCommand.left) -10.0 else 10.0) else if (watchInfo()?.isBreak != true) playPause()
                bannerLater(); return
            }
            if (bannerVisible && bannerFocus >= 0) {
                val acts = watchActions()
                if (acts.isEmpty()) { hideBanner(); return }   // no watchInfo (channels gone mid-program)
                when (cmd) {
                    RemoteCommand.left -> bannerFocus = max(0, bannerFocus - 1)
                    RemoteCommand.right -> bannerFocus = min(acts.size - 1, bannerFocus + 1)
                    else -> acts[min(bannerFocus, acts.size - 1)].run()
                }
                bannerLater(); return
            }
            // The spot: Select / Right skip it once its countdown is done, and do nothing before that.
            if (cmd != RemoteCommand.left && SpotOnAir.started != null) { skipSpot(); return }
            if (cmd == RemoteCommand.select && watchInfo()?.let { it.isBreak && it.next != null } == true) { startNextFromBreak(); return }   // the break card's OK
            if (cmd == RemoteCommand.left) { skip(-10.0); return }
            if (cmd == RemoteCommand.right) { skip(10.0); return }
            bannerVisible = true; bannerFocus = 0; barFocused = false
            bannerLater()
        }
    }
}

/** In a break, for its card: the viewer saw this program end, so it "just ended" whatever the clock says; otherwise the
 *  card gives the clock time it ended at. A break after a program watched behind the clock reads live (`watchInfo`),
 *  but its playback is still the started-over one, on this slot, until the next program (`watchTick`): that tells it
 *  from a break joined on the air, and from another program's break it ran into. */
fun AppModel.justEnded(info: WatchInfo): Boolean = !info.live || (playback?.mode == Playback.Mode.start && playback?.slot == info.slot)

/** In a break: the program that just ended, from its beginning (Play/Pause, or the break card's pill). */
fun AppModel.restartFromBreak() {
    val info = watchInfo() ?: return
    tune(info.channel.id, Playback.Mode.start, programStart = info.slot.start)
}

/** In a break: the next program, from its beginning, without waiting for its slot (Select, or the break card's pill). */
fun AppModel.startNextFromBreak() {
    val info = watchInfo() ?: return
    val next = info.next ?: return
    tune(info.channel.id, Playback.Mode.start, programStart = next.start)
}

/** Hide the banner 6 s from now. */
fun AppModel.bannerLater() = later("banner", seconds = 6.0) { if (overlay == null && trackMenu == null) { bannerVisible = false; bannerFocus = -1 } }
fun AppModel.hideBanner() { cancelTimer("banner"); bannerVisible = false; bannerFocus = -1; trackMenu = null }

/** Channel up (+1) / down (−1) through the visible channels, wrapping. From a channel outside them (typed, searched or
 *  Last channel under the Favorites guide), the next one above or below it on the dial. */
fun AppModel.flip(d: Int) {
    val list = visibleChannels
    val pb = playback
    if (list.isEmpty() || pb == null) return
    val i = list.indexOfFirst { it.id == pb.channelID }
    if (i >= 0) { if (list.size > 1) tune(list[((i + d) % list.size + list.size) % list.size].id, Playback.Mode.live); return }   // the only one: nothing to reload
    val n = channel(pb.channelID)?.number ?: 0
    tune((if (d > 0) list.firstOrNull { it.number > n } ?: list[0] else list.lastOrNull { it.number < n } ?: list[list.size - 1]).id, Playback.Mode.live)
}

// MARK: Number keys

/** The channel numbered `numbered` in this profile's lineup: a hidden one counts as missing. */
fun AppModel.channel(numbered: Int): Channel? = channels.firstOrNull { it.number == numbered && !isHidden(it.id) }
/** The channel the digits typed so far name. */
val AppModel.entryChannel: Channel? get() = channelEntry?.digits?.toIntOrNull()?.let { channel(numbered = it) }

/** A number key on the guide or the player with nothing over them: the box in the top-right corner collects up to
 *  three digits and tunes 2 s after the last one, at the third, or on OK. Digits do nothing anywhere else. */
fun AppModel.pressDigit(d: Int) {
    noteInput()
    if (overlay != null || editingField != null || trackMenu != null || (screen != Screen.guide && screen != Screen.watch)) return
    if (attracting) attractReset()   // the box wakes the screen instead of sitting on the screensaver
    val digits = (channelEntry?.takeIf { !it.missing }?.digits ?: "") + d
    channelEntry = AppModel.ChannelEntry(digits); lastEntry = channelEntry
    if (digits.length == 3) commitEntry() else later("entry", seconds = 2.0) { commitEntry() }
}

/** While the box collects digits, OK tunes now and Back cancels; any other press closes it and does what it does.
 *  True when the box took the press. */
fun AppModel.pressEntry(cmd: RemoteCommand): Boolean {
    if (channelEntry?.missing != false) return false
    if (cmd == RemoteCommand.select) { commitEntry(); return true }
    closeEntry()
    return cmd == RemoteCommand.back
}

/** Put the box away without tuning: a tap, a channel change or a screen went elsewhere. */
fun AppModel.closeEntry() { cancelTimer("entry"); channelEntry = null }

/** Tune to the typed number like a channel change (the tune-mode setting applies). The channel already on screen
 *  just closes the box; a number with no channel says so for 2 s and changes nothing. */
fun AppModel.commitEntry() {
    val e = channelEntry ?: return
    val n = e.digits.toIntOrNull()
    if (e.missing || n == null) return
    closeEntry()
    if (overlay != null || editingField != null || pip || (screen != Screen.guide && screen != Screen.watch)) return   // moved on, or away in picture in picture
    val ch = channel(numbered = n) ?: run {
        channelEntry = AppModel.ChannelEntry(e.digits, missing = true); lastEntry = channelEntry
        later("entry", seconds = 2.0) { channelEntry = null }
        return
    }
    watchChannel(ch)
}

/** A channel named outright (a typed number, Play on Channels): nothing if it is on in the player already, else live
 *  (the tune-mode setting applies) with the banner up, unless it is a break. */
fun AppModel.watchChannel(ch: Channel) {
    if (screen == Screen.watch && playback?.channelID == ch.id) return
    tune(ch.id, Playback.Mode.live)
    bannerVisible = watchInfo()?.isBreak != true   // a number names a channel, not what's on it
}

/** Options › Go to channel: up to three of the typed digits, given to the number box as if keyed. The field and Options
 *  go first (the box tunes only with neither up); with no digits Options stays open. */
fun AppModel.goToChannel(draft: String) {
    editingField = null
    val digits = draft.filter { it in '0'..'9' }.take(3)
    if (digits.isEmpty()) return
    closeOverlay()
    channelEntry = AppModel.ChannelEntry(digits); lastEntry = channelEntry
    commitEntry()
}

// MARK: Background

/** Leaving for the Home screen (Back from the guide, or the Home button): ask the server to stop both streams now,
 *  instead of leaving it transcoding until it notices nobody is pulling, and hold a started-over program's place.
 *  A live program needs nothing held: it rejoins live on the way back, like changing back to a channel.
 *  (Android keeps the process running after onStop, so no background-task wrapper is needed.) */
fun AppModel.enteredBackground() {
    if (backgrounded) return
    backgrounded = true
    val pb = playback
    val info = watchInfo()
    if (pb != null && pb.mode == Playback.Mode.start && !pb.paused && info != null && !info.live) {   // live: caught up, whatever the mode still says
        playback = pb.copy(offset = info.position, paused = true); resumeAfterBackground = true
        pauseArtAt = null   // held, not paused by the viewer: no art behind the Home screen
    } else if (pb != null && pb.mode == Playback.Mode.live && !pb.markDue) playback = pb.copy(fromStart = false)   // a caught-up start-over rejoins live on the way back: no longer from the beginning
    cancelTimer("seek"); closeEntry()   // a typed number doesn't tune behind the Home screen
    // A program held for the Home screen says paused, once, and its reports go on when the app comes back: a trip to
    // the Home screen is not a new play. One that is live again by now isn't held: its report ends here. So does one
    // past the 90 % mark: on Plex only its stop counts it (left paused, it was not counted in 12 minutes, measured).
    endReport(force = reporting?.marked == true)
    val r = reporting
    val held = watchInfo()
    if (r != null && !r.paused && held != null) r.copy(position = held.position, paused = true, sent = Instant.now()).let { reporting = it; sendReport(PlaybackReport.paused, it) }
    val server = server ?: return
    scope.launch { server.stopPlayback("watch"); server.stopPlayback("preview") }
    // A plain-http Plex link may come back on another network, where the guide's posters and preview would carry the
    // token before the return's pick finishes. Dropped now, that pick rebuilds it once its address checks out.
    val cfg = persisted.serverConfig
    if (!Platform.isTV && cfg?.addresses != null && cfg.baseURL.startsWith("http://")) this.server = null
}

/** Back from the Home screen: reload whatever is on screen (its stream was stopped), resume a program kept for Home
 *  where it was, and show the banner so the viewer sees where they landed. */
fun AppModel.returnedToForeground() {
    if (!backgrounded) return
    backgrounded = false
    noteInput()
    val pb = playback
    if (resumeAfterBackground && pb != null) { playback = pb.copy(paused = false, startedAt = Instant.now()); followEndOfProgram() }
    playback?.let { if (it.paused) playback = it.copy(startedAt = Instant.now()) }   // the reload below, or the address pick's, fetches a fresh stream, so Play needs no second one
    resumeAfterBackground = false
    fun reload() { foregroundSerial += 1; if (screen == Screen.watch) tunes += 1 }
    // A plain-http Plex link (dropped on the way out) picks first: the reload carries the token, maybe to a stranger's
    // LAN. With nothing verified to move to, it stays dropped and the reload finds none.
    val cfg = persisted.serverConfig
    val pickFirst = !Platform.isTV && cfg?.addresses != null && cfg.baseURL.startsWith("http://")
    pickingFirst = pickFirst
    if (!pickFirst) reload()
    if (screen == Screen.watch && watchInfo()?.isBreak != true) { bannerVisible = true; bannerFocus = -1; trackMenu = null; bannerLater() }   // a break's card says it all
    scope.launch {
        // The device may have left (or come home to) the server's network: an https link reloaded already and reloads
        // again if its address moves (a movie started on the old one); a dropped http link reloads below once checked.
        if (!Platform.isTV) { if (pickFirst) { pickPlexAddress(); pickingFirst = false } else networkChanged() }
        if (pickFirst && !backgrounded) reload()   // hidden again meanwhile: that return picks and reloads
        checkRecentlyAdded()   // opening the app brings the channels up to date
    }
}

// MARK: Soyboi spot

/** The bundled spots (res/raw), in the order they take turns, as URI strings ExoPlayer's MediaItem.fromUri takes. Each is
 *  30 s, 1080p H.264 + AAC. */
val AppModel.Companion.spotURLs: List<String>
    get() = listOf(R.raw.beacon_they_live, R.raw.beacon_rental, R.raw.beacon_trail, R.raw.beacon_cafe, R.raw.beacon_followed_home, R.raw.beacon_protest).map { "android.resource://${BuildConfig.APPLICATION_ID}/$it" }
val AppModel.Companion.spotLength: Double get() = 30.0

/** The spot this break opens with, or null. One trailer break in 15 with room for a whole spot (counted once per
 *  break, across launches), the spots taking turns; never on channel 99, never with the setting or this channel's
 *  trailers off. */
fun AppModel.dueSpot(ch: Channel, slot: Slot, at: Instant = Instant.now()): String? {
    val spots = AppModel.spotURLs
    val first = spots.firstOrNull() ?: return null
    if (spotOverride) { spotOverride = false; return first }
    if (!settings.houseSpots || !settings.trailerBreaks || !ch.trailerBreaks || ch.isScrambled ||
        slot.end.secondsSince(at) < AppModel.spotLength + 2) return null
    val d = AppModel.defaults
    val r = d.getString("spotRotation", null)?.let { runCatching { SpotRotation.fromJson(JSONObject(it)) }.getOrNull() } ?: SpotRotation()
    val due = r.next("${ch.id}|${slot.start.epochSecond}")
    d.edit().putString("spotRotation", r.toJson().toString()).apply()
    return if (due) spots[r.pick(spots.size)] else null
}

/** Seconds into the spot before it can be skipped. */
val AppModel.Companion.spotSkipDelay: Double get() = 5.0
/** The Sleep chip's choices after Off, in minutes; 0 is End of program. */
val AppModel.Companion.sleepSteps: List<Int> get() = listOf(0, 30, 60, 90)
/** The sleep toast comes this long before the pause; also the grace for a deadline passed while the player wasn't ticking. */
val AppModel.Companion.sleepWarning: Double get() = 60.0
/** Play after a pause longer than this reloads the stream at that spot.
 *  ponytail: Jellyfin kills an idle HLS job at 60 s and restarts it on demand; Plex within minutes (about 3, from server
 *  logs, undocumented); Emby unknown. Raise it only if a server dashboard shows sessions outliving it. */
val AppModel.Companion.stalePause: Double get() = 60.0

/** The house spot on screen: WatchScreen holds its stream, the remote and TalkBack need when it started and whether it
 *  can be skipped yet. Its own object since an extension can't add stored properties to AppModel. Its fields are Compose state, like the model's. */
object SpotOnAir {
    var started by mutableStateOf<Instant?>(null)
    /** The 5 s countdown is done: OK / Right (a tap on touch) end the spot. */
    var skippable by mutableStateOf(false)
    var end: () -> Unit = {}
}

/** WatchScreen: the spot started playing (`end` hands over to the trailers, like the spot's own end), or, with null, it's gone. */
fun AppModel.spotChanged(end: (() -> Unit)?) {
    cancelTimer("spot")
    SpotOnAir.started = if (end == null) null else Instant.now(); SpotOnAir.skippable = false; SpotOnAir.end = end ?: {}
    if (end != null) later("spot", seconds = AppModel.spotSkipDelay) { SpotOnAir.skippable = true }
}

/** OK / Right, or a tap on the Skip chip, during the spot: once the countdown is done, end it like its own end. */
fun AppModel.skipSpot() {
    if (SpotOnAir.started == null || !SpotOnAir.skippable) return
    val end = SpotOnAir.end
    spotChanged(null); end()
}

fun AppModel.goLast() {
    val c = lastChannel
    if (c != null) tune(c.id, Playback.Mode.live) else toast("No last channel yet. Change channels first.")
}

/** Left / Right while watching: 10 s back or ahead per press. The player moves the picture as far inside the stream it
 *  has (`seek`); a stream that does not reach is loaded again from the new spot. Rewinding a live program time-shifts
 *  it; fast-forwarding a shifted one can catch up to live. Under the stand-by card a program started over is loaded from
 *  the new spot, past one the server can't deliver; the clock takes a live one past it. */
fun AppModel.skip(seconds: Double) {
    var pb = playback ?: return
    if (standBy != null && pb.mode != Playback.Mode.start) return
    val info = watchInfo() ?: return
    bannerVisible = true; bannerLater()
    val runtime = info.slot.item.runtime
    val sinceStart = Instant.now().secondsSince(info.slot.start)
    if (info.position >= runtime) return   // a trailer break: nothing to scrub
    // A program ahead of the clock (started before it aired) has no live point to catch up to: it stays time-shifted,
    // also once its slot is on the air, and a skip moves it 10 s, not back to the clock.
    val liveEdge = if (sinceStart > 0 && info.position < sinceStart + 1) sinceStart else Double.POSITIVE_INFINITY
    val target = max(0.0, minOf(info.position + seconds, runtime - 1, liveEdge))
    val fromStart = pb.fromStart && info.slot == pb.slot   // not onto the next program, joined midway once the kept slot ended
    // Paused, `startedAt` says how fresh the stream is (`togglePause`, WatchScreen's `load`): a skip keeps that, and past
    // `stalePause` the player is told to ask for a new stream instead of seeking in one the server has dropped.
    val fresh = if (pb.paused) pb.startedAt else Instant.now()
    val stale = pb.paused && Instant.now().secondsSince(pb.startedAt) > AppModel.stalePause
    // Ahead to within 5 s of live is live: every seek on the way back and forth put the clock back by as long as its
    // picture stood still (`seekLanded`), and back 10 then ahead 10 means live.
    // ponytail: 5 s covers a few seeks. Keep the sum of those corrections in Playback if a slow server leaves viewers short of live.
    if (target >= liveEdge - (if (seconds > 0) 5 else 1) && !pb.paused) {   // caught up, or never left live; a paused one stays paused, at the live point at most
        if (info.live) return   // not the mode: a program that has caught up reads live before the tick says so
        pb = Playback(pb.channelID, Playback.Mode.live, programStart = info.slot.start, slot = info.slot, tracks = pb.tracks, fromStart = fromStart)
    } else {
        pb = Playback(pb.channelID, Playback.Mode.start, programStart = info.slot.start, offset = target, startedAt = fresh, paused = pb.paused, slot = info.slot, tracks = pb.tracks, fromStart = fromStart)
    }
    playback = pb
    followEndOfProgram()
    skipCue = if (seconds < 0) -1 else 1; later("skip-cue", seconds = 1.0) { skipCue = 0 }
    if (standBy != null) { tryAgain(); bannerVisible = true; bannerLater(); return }   // no picture to move
    seek = AppModel.Seek(seek.n + 1, seek.moved + (if (pb.mode == Playback.Mode.live) sinceStart else target) - info.position, stale)
}

/** A skip's seek left the picture `behind` seconds further behind the program's clock than it was (WatchScreen's player
 *  says so once it plays again): the clock ran on while the picture stood still, and the picture may have come back a
 *  key frame past where it was sent (then `behind` can be negative). The clock follows the picture, by a minute at
 *  most and never to before the program's start. Left alone, every skip moved the two further apart, and the break
 *  cut that much off the program's ending, or came that much after it. A live program stays on the clock. A clock that
 *  stands (`pictureRuns`) has nothing to give back. */
fun AppModel.seekLanded(behind: Double) {
    val pb = playback ?: return
    if (pb.mode != Playback.Mode.start || pb.paused || !pictureRuns) return
    playback = pb.copy(startedAt = minOf(pb.startedAt.plusSeconds(max(-60.0, min(behind, 60.0))), Instant.now().plusSeconds(pb.offset)))
    followEndOfProgram()
}

/** Play/Pause: live becomes time-shifted and paused; paused resumes (a paused break goes back to live); playing pauses.
 *  `at` is the tick's own second when the sleep timer pauses: read a moment later, a program in its last second could
 *  be over, and the pause would land on what live has moved on to. */
fun AppModel.togglePause(at: Instant = Instant.now()) {
    var pb = playback ?: return
    val info = watchInfo(at) ?: return
    // `info.live`, not the mode: a started-over program that has caught up reads live before the tick says so,
    // all through its break. A mark still owed for the same slot stays owed: the paused break reports it once the
    // server is back.
    val same = info.slot == pb.slot   // as in `skip`
    pb = if (info.live) Playback(pb.channelID, Playback.Mode.start, programStart = info.slot.start, offset = info.position, paused = true, slot = info.slot, tracks = pb.tracks, fromStart = pb.fromStart && same, markDue = pb.markDue && same)
    else if (pb.paused) {
        // A paused break (the sleep timer, headphones pulled, the audio focus lost) held nothing: Play goes back to the
        // clock, where the break carries on into the next program or is long over.
        if (info.isBreak) { tune(info.channel.id, Playback.Mode.live, force = true); return }
        if (at.secondsSince(pb.startedAt) > AppModel.stalePause) tunes += 1   // the server has likely dropped the stream
        pb.copy(startedAt = at, paused = false, held = false)
    }
    else pb.copy(offset = info.position, startedAt = at, paused = true)
    playback = pb
    followEndOfProgram()
    if (pb.paused) armPauseArt()
    bannerVisible = true; bannerLater()
}

/** The viewer's Play/Pause on a program. Under the stand-by card there is nothing to pause or play: it tries again. */
private fun AppModel.playPause() { if (standBy == null) togglePause() else tryAgain() }

/** The program under the stand-by card, now: loaded at its place, and playing if it was paused. The card goes, so the
 *  usual loader answers the press. */
fun AppModel.tryAgain() {
    standBy = null; hideBanner()
    val pb = playback
    if (pb?.paused == true) { playback = pb.copy(paused = false, held = false, startedAt = Instant.now()); followEndOfProgram() }
    if (server != null) { tunes += 1; return }
    // A dropped plain-http link picks its address first (a pick that finds one reloads). None again: the load brings the card back.
    scope.launch { networkChanged(); if (server == null && screen == Screen.watch && standBy == null) tunes += 1 }
}

/** The stand-by card for a request that got no answer: the server's silence, or this device with no network at all.
 *  `line`: the technical text. */
fun AppModel.silent(line: String?): StandBy =
    StandBy(if (AppModel.noNetwork) StandBy.offline else "${persisted.serverConfig?.name ?: "The server"} isn’t answering.", detail = line)

/** "Trying again by itself." is true of the card: not of a refusal, nor while the program is paused. */
val AppModel.standByTries: Boolean get() = standBy?.tries == true && (playback?.paused != true || playback?.held == true)

/** A call, an alarm or the assistant took the audio for a while and ExoPlayer holds itself (`began`), or the player is
 *  playing again. The program is held as by Play/Pause for as long and plays on from the same place: left running, the
 *  picture came back behind the clock and the break cut the program's ending by as much. WatchScreen keeps a held
 *  player asked to play, as it asks any that isn't paused, so the hold ends when the system lets it play: after the
 *  call, or on the way back from the call's own screen. A break and channel 99 hold nothing. `resume` false gives the
 *  hold up, a plain pause from there on (headphones pulled, the audio lost for good, a separate Pause key, the sleep
 *  timer). A skip or another tune end it too.
 *  Play pressed while the call is still on is held again at once, and so is any program whose request for the audio
 *  is refused (only a call refuses it): WatchScreen's `sync` and `ask`, which asks again until the call lets go.
 *  ponytail: a hold longer than `stalePause` ends with a moment of the old stream before the reload that saves a
 *  dropped one. */
fun AppModel.audioInterrupted(began: Boolean, resume: Boolean = true) {
    val pb = playback ?: return
    if (began) {
        val info = watchInfo() ?: return
        if (backgrounded || pb.paused || info.isBreak || info.channel.isScrambled) return
        togglePause(); playback = playback?.copy(held = true)
        if (overlay != null) hideBanner()   // Program info is up: the pause's banner would be stranded under it
    } else if (pb.held) {
        if (!resume) { playback = pb.copy(held = false); return }
        if (backgrounded) return   // away: it stays held, and the way back asks the player again
        togglePause()
        autoOffWarnedAt = null   // a warning from before the hold is spent: Auto off warns again before it pauses
        if (bannerFocus < 0) hideBanner()   // it plays on as it was: no banner for that, unless the viewer is in it
    }
}

/** Paused this long with no press, the program's art covers the paused picture (WatchScreen). */
val AppModel.Companion.pauseArtDelay: Double get() = 15.0

/** The pause, or a press while paused: the art comes `pauseArtDelay` after the next whole second, the screen's tick, so
 *  what `pauseArtShown` says is what is drawn. */
fun AppModel.armPauseArt() { pauseArtAt = Instant.ofEpochSecond(Instant.now().epochSecond + 1 + AppModel.pauseArtDelay.toLong()) }

/** The program's art is over the paused picture: not on channel 99 (it draws itself), not in a break nor under the
 *  stand-by card (a card or a trailer is on, not the program) nor in picture in picture. WatchScreen draws it from this
 *  and the remote's Back reads it, so they agree. */
fun AppModel.pauseArtShown(at: Instant = Instant.now()): Boolean {
    val due = pauseArtAt ?: return false
    if (playback?.paused != true || standBy != null || pip || at < due) return false
    val info = watchInfo(at) ?: return false
    return !info.channel.isScrambled && !info.isBreak   // channel 99, or a break (its card or a trailer is on): nothing of the program to put away
}

fun AppModel.Companion.sleepLabel(minutes: Int?): String = minutes?.let { if (it == 0) "End of program" else "$it min" } ?: "Off"
fun AppModel.cycleSleep() {
    val i = sleep?.let { AppModel.sleepSteps.indexOf(it.minutes) } ?: -1
    setSleep(if (i + 1 < AppModel.sleepSteps.size) AppModel.sleepSteps[i + 1] else null)
}
/** Arm (0 = when the program on screen ends, in a break when the next one ends) or clear (null). A whole second, the
 *  tick's. End of program is the last whole second inside the program, never the break's first. A packed short ends
 *  with its slot, not its runtime (`watchInfo`'s caught-up rule uses the same bound). */
fun AppModel.setSleep(minutes: Int?) {
    val info = watchInfo()
    if (minutes == null || info == null) { sleep = null; return }
    val now = Instant.now().epochSeconds
    val at = if (minutes > 0) ceil(now + minutes * 60.0) else {
        val end = if (!info.isBreak) now + minOf(info.slot.item.runtime, info.slot.duration) - info.position else {
            // A time-shifted break doesn't roll into `next`: when it runs out, live picks up what is on air then
            // (`watchInfo`'s caught-up rule), or the program after that if it is already in its own break.
            val handover = instantOf(now + info.slot.duration - info.position)
            var next = if (info.live) info.next else slotOnAir(info.channel, handover)
            if (!info.live && next != null && next.itemEnd <= handover) next = slotOnAir(info.channel, next.end)
            (next?.itemEnd ?: info.slot.end).epochSeconds
        }
        maxOf(ceil(now) + 1, ceil(end) - 1)
    }
    // A re-arm (a pause or Play) a moment after the one-minute toast keeps it gone: the rounding can put the new
    // deadline a fraction over the minute.
    val prev = sleep
    val warned = at - now <= AppModel.sleepWarning || (prev?.minutes == 0 && prev.warned && at - now <= AppModel.sleepWarning + 1)
    sleep = AppModel.Sleep(instantOf(at), minutes, warned = warned)
}
/** End of program follows the program on screen: its end is read again after anything that moves it against the clock
 *  (a tune, Pause or Play, a skip, a wait for its picture, the return of a program kept for Home). */
fun AppModel.followEndOfProgram() { if (sleep?.minutes == 0) setSleep(0) }
/** When the timer goes off: its whole second, except that End of program waits while its program is paused or waits for
 *  its picture (`WatchInfo.stands`). The program's end moves on with the clock then, so it reads what is left of the
 *  program, never under a second, until the program goes on and arms it again. */
fun AppModel.sleepAt(at: Instant = Instant.now()): Instant? {
    val s = sleep ?: return null
    val info = if (s.minutes == 0) watchInfo(at) else null
    if (info == null || !info.stands || info.isBreak) return s.at
    return instantOf(at.epochSeconds + max(1.0, minOf(info.slot.item.runtime, info.slot.duration) - info.position))
}
/** "Sleep in 38 min" (the banner's status line), or spoken, "38 minutes left". Minutes rounded up. */
fun AppModel.sleepText(at: Instant = Instant.now(), spoken: Boolean = false): String? {
    val due = sleepAt(at) ?: return null
    val m = maxOf(1, ceil(due.secondsSince(at) / 60).toInt())
    return if (spoken) "$m minute${if (m == 1) "" else "s"} left" else "Sleep in $m min"
}

/** Banner buttons: [Pause | Play | Try again] (not in a break; no Pause or Play on a phone), [Start over | Back to live], Program info, Audio, Subtitles,
 *  Last channel · N, Sleep · Off. Audio and Subtitles open a list of the program's tracks over the button, the one on checked. */
fun AppModel.watchActions(): List<WatchAction> {
    val info = watchInfo() ?: return emptyList()
    val ch = info.channel; val slot = info.slot
    val a = ArrayList<WatchAction>()
    if (!info.isBreak) a += WatchAction(if (standBy != null) "Try again" else if (playback?.paused == true) "Play" else "Pause") { playPause() }
    if (info.live) a += WatchAction("Start over") { tune(ch.id, Playback.Mode.start, programStart = slot.start) }
    else a += WatchAction("Back to live") { tune(ch.id, Playback.Mode.live, force = true) }
    a += WatchAction("Program info") { openInfo(ProgramKey(ch.id, slot.start)) }
    for ((kind, name) in listOf(MediaTrack.Kind.audio to "Audio", MediaTrack.Kind.subtitle to "Subtitles")) {
        if (trackChoices(kind).size >= 2) a += WatchAction(name) { openTrackMenu(kind) }   // one audio track: nothing to pick
    }
    lastChannel?.let { last -> a += WatchAction("Last channel · ${last.number}") { goLast() } }
    a += WatchAction("Sleep · " + AppModel.sleepLabel(sleep?.minutes)) { cycleSleep() }
    if (Platform.device == "phone" && a[0].label in listOf("Pause", "Play")) a.removeAt(0)   // the picture's own is up with these (`PictureControls`)
    return a
}

/** A row of the banner's Audio or Subtitles list. */
class TrackChoice(val label: String, val on: Boolean, val apply: (TrackSelection) -> TrackSelection)

/** The banner's open Audio or Subtitles list: which, and the row the remote is on. */
data class TrackMenu(val kind: MediaTrack.Kind, val focus: Int)

/** The rows of the banner's Audio or Subtitles list, the one playing marked `on`. Subtitles: Off, Forced only (only while
 *  it's the choice: the server's pick, which the list can't offer back once left), then each track. */
fun AppModel.trackChoices(kind: MediaTrack.Kind): List<TrackChoice> {
    val item = watchInfo()?.slot?.item ?: return emptyList()
    val tracks = playbackTracks.filter { it.kind == kind }
    val sel = trackSelection(playbackTracks, item.id)
    if (kind == MediaTrack.Kind.audio) {
        val on = tracks.indexOfFirst { it.id == sel.audioID }.takeIf { it >= 0 } ?: tracks.indexOfFirst { it.isSelected }.takeIf { it >= 0 }
            ?: tracks.indexOfFirst { it.isDefault }.takeIf { it >= 0 } ?: 0
        return tracks.mapIndexed { i, t -> TrackChoice(AppModel.trackName(t, tracks), i == on) { it.copy(audioID = t.id) } }
    }
    if (tracks.isEmpty()) return emptyList()
    val rows = arrayListOf(TrackChoice("Off", sel.subtitle == TrackSelection.Subtitle.off) { it.copy(subtitle = TrackSelection.Subtitle.off) })
    if (sel.subtitle == TrackSelection.Subtitle.auto) rows += TrackChoice("Forced only", true) { it.copy(subtitle = TrackSelection.Subtitle.auto) }
    for (t in tracks) {
        val s = TrackSelection.Subtitle.track(t.id)
        rows += TrackChoice(AppModel.trackName(t, tracks), sel.subtitle == s) { it.copy(subtitle = s) }
    }
    return rows
}

/** The banner's Audio or Subtitles button: its list opens on the choice that's on, and holds the banner up. */
fun AppModel.openTrackMenu(kind: MediaTrack.Kind) {
    cancelTimer("banner")
    trackMenu = TrackMenu(kind, trackChoices(kind).indexOfFirst { it.on }.coerceAtLeast(0))
}

/** Up / Down move through the list (a drag too), OK plays the choice (a reload, unless it's the one on), Back puts the
 *  list away. Left / Right do nothing while it's open. */
fun AppModel.pressTrackMenu(cmd: RemoteCommand) {
    val m = trackMenu ?: return
    val c = trackChoices(m.kind)
    when (cmd) {
        RemoteCommand.up, RemoteCommand.down ->
            trackMenu = m.copy(focus = (m.focus + if (cmd == RemoteCommand.down) 1 else -1).coerceIn(0, maxOf(0, c.size - 1)))
        RemoteCommand.select -> {
            trackMenu = null; bannerLater()
            c.getOrNull(m.focus)?.takeIf { !it.on }?.let { setTracks(change = it.apply) }
        }
        RemoteCommand.back -> { trackMenu = null; bannerLater() }
        else -> {}
    }
}

/** "English"; the server's own title ("Commentary", "English (AC3 5.1)") when the language is unknown or shared by another track. */
fun AppModel.Companion.trackName(t: MediaTrack, among: List<MediaTrack>): String {
    val lang = MediaTrack.languageName(t.language)
    val shared = among.count { it.language == t.language } > 1
    return if ((lang == null || shared) && t.title.isNotEmpty()) t.title else lang ?: "Track ${t.id}"
}

/** Per-program override from the banner: the player reloads at the current position with the new tracks.
 *  The override holds for that program only (`itemID`, default the one on now). A subtitle the viewer changes is
 *  theirs from then on (`bySettings` cleared: on Plex it stays on the film, as in Plex's own apps); the subtitle
 *  retry's Off (`viewer` false) keeps whose choice it was. Either one sets `subtitleSet`. Until then an Audio pick takes
 *  the subtitle the Settings give for the audio just picked (Foreign language: the dub turns them off, the original on
 *  again). On Plex, where the Settings' answer would be the film's selected subtitle, that is the track being left (or
 *  one the account chose for itself), so it is Off instead. */
private fun AppModel.setTracks(itemID: String? = null, viewer: Boolean = true, change: (TrackSelection) -> TrackSelection) {
    val pb = playback ?: return
    val id = itemID ?: watchInfo()?.slot?.item?.id ?: return
    val was = trackSelection(playbackTracks, id)
    var sel = change(was)
    var set = pb.tracks?.let { it.itemID == id && it.subtitleSet } ?: false
    if (sel.subtitle != was.subtitle) { set = true; if (viewer) sel = sel.copy(bySettings = false) }
    else if (sel.audioID != was.audioID && !set) {
        var next = settingsTracks(playbackTracks, pickedAudio = sel.audioID).subtitle
        if (server?.kind == ServerKind.plex && next == TrackSelection.Subtitle.auto && was.subtitle is TrackSelection.Subtitle.track) next = TrackSelection.Subtitle.off
        sel = sel.copy(subtitle = next)
    }
    if (viewer) standBy = null   // the viewer's own try, as `tryAgain`
    playback = pb.copy(tracks = Playback.TrackOverride(id, sel, set)); tunes += 1
}

/** Program `itemID`, asked for with a subtitle, didn't start: reload it at the same position with subtitles off. */
fun AppModel.dropSubtitles(itemID: String) {
    setTracks(itemID, viewer = false) { it.copy(subtitle = TrackSelection.Subtitle.off) }
    toast("Couldn’t show subtitles for this one.")
}

/** The sleep timer's pause, Auto off's too, for a deadline `due`. Paused by hand already: the pause stands, the
 *  caller's toast says why nothing follows. Held for a call: a plain pause from here on, or the call's end would
 *  play on after the good night. Late for a started-over program that is over, live on another program by now
 *  (End of program armed in its last second, a tick that came late): its own break holds, not the program live has
 *  moved on to. Only for one that ended with the deadline, within 2 s: ended long before, it is not what the viewer
 *  has been looking at. In a break the pause is the ordinary one, and that break holds. */
private fun AppModel.sleepPause(pb: Playback, info: WatchInfo, due: Instant, now: Instant) {
    val kept = pb.slot
    if (pb.paused) playback = pb.copy(held = false)
    else if (pb.mode == Playback.Mode.start && info.live && !info.isBreak && kept != null &&
        due.secondsSince(pb.startedAt) <= minOf(kept.item.runtime, kept.duration) - pb.offset + 2)
        playback = pb.copy(offset = pb.offset + now.secondsSince(pb.startedAt), startedAt = now, paused = true)
    else togglePause(now)
    if (overlay != null) hideBanner()   // Program info is up: the pause's banner would be stranded under it
}

/** Auto off: after 4 hours (`autoOffAfter`) with no input (`noteInput`) the program pauses, as the sleep timer pauses
 *  it, the way a TV turns itself off, so a stream isn't left running all night. A toast a minute before asks whether
 *  anyone is watching, and always comes first: a program that plays again with no input past the 4 hours (a call's
 *  hold ending) gets its minute too. Only while it plays on screen: not paused or held, not away or in picture in
 *  picture, whose ends count as input. A house spot plays out first. The server's stream isn't stopped: Play goes
 *  on from there. True when it paused. */
private fun AppModel.autoOffCheck(pb: Playback, info: WatchInfo, now: Instant): Boolean {
    if (!settings.autoOff || pb.paused || backgrounded || pip ||
        lastInput.plusSeconds(autoOffAfter).secondsSince(now) > AppModel.sleepWarning) return false
    val warned = autoOffWarnedAt
    if (warned == null || warned < lastInput) {
        autoOffWarnedAt = now
        toast(if (Platform.isTV) "Still watching? Press any button to keep the channel on."
              else "Still watching? ${Platform.verb} anywhere to keep the channel on.")
        return false
    }
    if (now.secondsSince(warned) < AppModel.sleepWarning || SpotOnAir.started != null) return false
    autoOffWarnedAt = null   // a tap from here is Play again (`watchTap`)
    sleepPause(pb, info, due = now, now = now)
    toast("Auto off. Good night.")
    return true
}

/** In Auto off's warning minute the first press or tap on the player only answers it (pressWatch, `watchTap`): "any
 *  button" and "anywhere" must not pause, skip or change the channel it keeps on. True when it answered.
 *  ponytail: input that comes another way (a number key, a tap on the banner's buttons) answers nothing, so the next
 *  press or tap in that minute is still taken as the answer; count the inputs since the warning if that bothers anyone. */
fun AppModel.answersAutoOff(): Boolean {
    val w = autoOffWarnedAt ?: return false
    if (Instant.now().secondsSince(w) >= AppModel.sleepWarning) return false
    autoOffWarnedAt = null; noteInput()
    return true
}

/** Auto off's wait for input: 4 hours, or the debug build's `autoOffMinutesOverride` for this run. */
val AppModel.autoOffAfter: Double get() = (autoOffOverride ?: 240) * 60.0

/** The prototype's onTick: a started-over program that has caught up (`watchInfo`) goes back to live. Also marks a
 *  program started from its beginning watched on the server once it has played to 90%, and then reports its progress
 *  (`reportTick`), on every way out of the first part. */
fun AppModel.watchTick(at: Instant = Instant.now()) { try { tick(at) } finally { reportTick(at) } }

private fun AppModel.tick(at: Instant) {
    var pb = playback ?: return
    if (screen != Screen.watch) return
    val info = watchInfo(at) ?: return
    // The sleep timer, before the caught-up rule below so nothing overwrites its pause in the same tick. Behind the Home
    // screen this tick keeps running (the produceState loop outlives onStop): the deadline waits for the return from
    // Home. Only from Home: in picture in picture the activity stays started, so the deadline fires and pauses there.
    val s = sleep
    if (s != null && !backgrounded) {
        val due = sleepAt(at) ?: s.at
        val left = due.secondsSince(at)
        if (left > 0) {
            if (left <= AppModel.sleepWarning && !s.warned) { s.warned = true; toast("Sleep timer. One minute left.") }
        } else if (SpotOnAir.started == null) {   // a spot on screen plays out first; the next tick after it stops
            sleep = null   // first, so no tick fires it twice
            if (left > -AppModel.sleepWarning) {   // passed while not ticking: a minute late is still honest, later is dropped
                sleepPause(pb, info, due, at)
                toast("Sleep timer. Good night.")
                return
            }
        }
    }
    if (autoOffCheck(pb, info, at)) return
    // Caught up (`watchInfo`) and a program is on: live from here, joined as a tune to what is on would (a kept
    // slot left behind must not come back when the clock gets to it), before the mark below reads the playback.
    // A break is left as it is: it reads live already, a mark still owed is reported in it, and the toast comes
    // with the next program. Not behind the Home screen either, where this tick keeps running: the toast is for a
    // viewer. A kept slot with no break to speak of (a packed short started before it aired: none, or under the
    // second a tick takes to see one) is its own program again at another place under the same load key: the
    // stream is asked to move.
    if (pb.mode == Playback.Mode.start && info.live && !info.isBreak && !backgrounded) {
        endReport()   // while the playback still says where its program got to
        if (info.slot == pb.slot && info.slot.duration - info.slot.item.runtime < 1) tunes += 1
        pb = Playback(pb.channelID, Playback.Mode.live, programStart = info.slot.start, slot = info.slot)
        playback = pb
        toast("Caught up. Back to live.")
    }
    // Only the program tuned counts, with its picture running, not its break (trailers, the spot) nor channel 99. Once
    // per playback, no toast, a failure only logged. No server (a plain-http link dropped while away): a later tick of
    // this slot reports it once it's back, its break too.
    // The library's own `watched` stays as it is, so the lineup doesn't change under the viewer: the Unwatched
    // channel drops the program at the next library refresh.
    val server = server
    if (pictureRuns && pb.fromStart && info.slot == pb.slot && (!info.isBreak || pb.markDue) && !info.channel.isScrambled &&
        info.position >= 0.9 * info.slot.item.runtime) {
        if (server == null) { if (!pb.markDue) playback = pb.copy(markDue = true) }
        else {
            playback = pb.copy(fromStart = false)
            val item = info.slot.item
            // A report on this program carries the whole length in its stop from here, one that ends in this very tick
            // too (a skip to the live edge). Plex counts a viewing itself when that stop comes past 90 % (measured on PMS
            // 1.43): with this mark too, twice.
            val r = reporting
            if (r != null && r.channelID == info.channel.id && r.slot == info.slot) {
                reporting = r.copy(marked = true)
                if (server.kind == ServerKind.plex) return
            }
            scope.launch {
                try { server.markWatched(item) } catch (e: Exception) {
                    if (e is kotlinx.coroutines.CancellationException) throw e
                    println("markWatched: $e")
                }
            }
        }
    }
}

/** Progress reports for a program started from its beginning (Start over, Watch now, the guide's Play, the "Start from
 *  the beginning" tune mode), as the servers' own apps send them, so the server's Continue Watching keeps its place.
 *  Live viewing is never reported. Nothing goes out before the program has played 5 % of its length (30 s at least), so
 *  channel surfing leaves no marks; then the start, while it plays (a start can't say paused), where it is every 10 s
 *  while it plays and at once on a pause or a play, and the stop (`endReport`). One report per viewing (`reportedSlot`).
 *  Nothing while paused (on Jellyfin each report keeps a paused transcode alive), nor while the picture doesn't run (the
 *  place stands: it isn't playing), nor behind the Home screen, where this tick keeps running. */
private fun AppModel.reportTick(at: Instant) {
    endReport()
    if (screen != Screen.watch || backgrounded || !pictureRuns) return
    val pb = playback ?: return
    val info = watchInfo(at) ?: return
    val r = reporting
    if (r != null) {
        val send = r.paused != pb.paused || !pb.paused && at.secondsSince(r.sent) >= 10
        val next = r.copy(position = info.position, paused = pb.paused, sent = if (send) at else r.sent)
        reporting = next
        reportedSlot = r.slot   // a Start over before the mark keeps it: still this viewing's
        if (send) sendReport(if (pb.paused) PlaybackReport.paused else PlaybackReport.playing, next)
    } else if (pb.fromStart && !pb.paused && info.slot == pb.slot && reportedSlot != info.slot && !info.live && !info.isBreak &&
               !info.channel.isScrambled && server != null && info.position >= max(30.0, 0.05 * info.slot.item.runtime)) {
        val next = ProgressReport(info.channel.id, info.slot, info.position, paused = false, sent = at)
        reporting = next
        reportedSlot = next.slot
        sendReport(PlaybackReport.start, next)
    }
}

/** Ends the progress report once what is tuned is no longer its program from the beginning: another channel or program,
 *  its break, live again (Back to live, Watch live, a skip to the live edge, caught up), or the player gone (`force`:
 *  `stopWatch`; a viewing that goes on, under an activity made again, then has a report of its own). Start over, a pause
 *  and the other skips keep it; Start over past the app's own 90 % mark ends it, so the viewing to the mark counts, and
 *  the new one has a report of its own. The stop says where the program is while it is still the playback, up to its
 *  end, so a missed tick leaves no old place; else where it was at the last tick, so the last place before it went
 *  live. Once the mark has fired, it says its whole length, so a server keeps no place in a program the app has just
 *  marked watched. Runs first thing in every load, on the way Home, in the tick (a skip seeks inside the stream: no
 *  load) and as a caught-up program goes live. */
fun AppModel.endReport(force: Boolean = false) {
    val r = reporting ?: return
    if (!force && screen == Screen.watch) {
        val info = watchInfo()
        if (info != null && info.channel.id == r.channelID && info.slot == r.slot && !info.isBreak && !info.live &&
            (!r.marked || playback?.fromStart != true)) return
    }
    reporting = null
    if (force) reportedSlot = null
    val pb = playback
    val at = if (pb != null && pb.mode == Playback.Mode.start && pb.channelID == r.channelID && pb.slot == r.slot)
        min(clock(pb, r.slot).place(Instant.now()), r.slot.item.runtime) else r.position
    sendReport(PlaybackReport.stop, r, if (r.marked) r.slot.item.runtime else at)
}

/** Puts a report on the chain: it goes once the one before it is done. A cancelled load can't cut it short. */
private fun AppModel.sendReport(event: PlaybackReport, r: ProgressReport, position: Double = r.position) {
    val server = server ?: return
    val before = reportTail
    reportTail = scope.launch { before?.join(); server.report(event, r.slot.item, position, "watch") }
}

/** A progress report under way (`reportTick`): its program's channel and slot; where it was at the last tick; whether the
 *  app's 90 % mark has fired (`tick` says so); whether the last report said paused, and when it went. */
data class ProgressReport(val channelID: String, val slot: Slot, val position: Double, val marked: Boolean = false, val paused: Boolean, val sent: Instant)
