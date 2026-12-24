package com.rerunguide.app

import android.content.Context
import android.graphics.Bitmap
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.BackgroundColorSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.CaptioningManager
import android.widget.TextView
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.EaseInOut
import androidx.compose.animation.core.EaseOut
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInParent
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.findViewTreeLifecycleOwner
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import com.rerunguide.core.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.IOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.time.Instant
import java.time.temporal.ChronoUnit
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.random.Random
import androidx.media3.common.MediaItem as ExoItem

/** Now playing: full-screen ExoPlayer, break trailers / station card, stand-by card, channel banner, static flash.
 *  The clock is the source of truth (prototype `wInfo`): the player loads the current program at the clock's offset
 *  and is reloaded when the (channel, slot, tune, break) key changes; banner/focus/pause changes never touch it.
 *  Only the clock of a program started over waits for the picture (`runs` in `stage`, `AppModel.pictureTurned`). */
@Composable
fun WatchScreen() {
    val model = LocalModel.current
    val loaded = remember { mutableStateOf<Loaded?>(null) }
    /** The station card on screen (tune-in / break), cleared 1.5 s after it was set. */
    var ident by remember { mutableStateOf<Ident?>(null) }
    val scope = rememberCoroutineScope()
    /** A load under the key on screen: the break's hand-off (the spot or a trailer over or failed) or a skip's
     *  reload in place. A new key, the next such load, or leaving cancels it and its requests. */
    var handOff by remember { mutableStateOf<Job?>(null) }
    // TimelineView(.periodic(from: .timelineOrigin, by: 1)): ticks on whole seconds; `onChange(of: now)` → watchTick.
    val now by produceState(wholeSecond()) {
        while (true) {
            delay(1000 - System.currentTimeMillis() % 1000)
            val n = wholeSecond()
            if (n != value) { value = n; model.watchTick(n) }
        }
    }
    val info = model.watchInfo(now)
    val key = model.loadKey(info)
    val current = loaded.value?.takeIf { it.key == key }
    // For TalkBack (Accessibility.kt): this key's load only, never the last one's. An equal value writes nothing.
    // While the next trailer is fetched the last name stays: gone and back, the whole line would be read twice.
    SideEffect { if (current?.url != null || current?.trailer == null) model.trailerOnAir = current?.trailer }
    // A station card and channel 99 play nothing for the player to hold the screen with (its keepScreenOn follows
    // isPlaying): off TV the display timed out mid-break and onStop stopped the stream. Paused (the sleep timer's stop),
    // the device's own sleep takes over. On TV a break dims and sleeps like any screen without video, as it did. The
    // stand-by card too, while it tries by itself: the phone would lock before its first try.
    val view = LocalView.current
    val offAir = !Platform.isTV && info != null && (model.standByTries || (info.isBreak || info.channel.isScrambled) && model.playback?.paused != true)
    DisposableEffect(offAir) { view.keepScreenOn = offAir; onDispose { view.keepScreenOn = false } }

    fun showIdent(kicker: String, sub: String, sting: StationSting.Kind, title: String? = null) {
        if (!model.settings.stationIdents) return
        ident = Ident(kicker, sub, title, model.identSerial)
        StationSting.shared.play(sting)
    }

    val window = LocalWindowRect.current
    Box(Modifier.at(window).background(Color.Black).backgroundTap { model.watchTap() }.stageIn(window)) {
        if (info != null) {
            stage(info, current, now, loaded, ident) { k, tries -> handOff?.cancel(); handOff = scope.launch { load(model, loaded, k, skipSpot = true, tries = tries) } }
        }
    }
    LaunchedEffect(key) {
        handOff?.cancel()
        if (key?.isBreak != false || key.slot != loaded.value?.key?.slot) model.standBy = null   // its program is over
        load(model, loaded, key)
    }
    LaunchedEffect(ident) {
        if (ident == null) return@LaunchedEffect
        delay(1500)
        ident = null   // fades out over 0.4 s (the AnimatedContent's exit)
    }
    LaunchedEffect(model.identSerial) {   // initial too: tune() from the guide bumps it before this screen exists
        val i = info ?: return@LaunchedEffect
        if (model.rewind != null) return@LaunchedEffect   // a start-over from the guide rewinds instead
        showIdent("YOU’RE WATCHING", if (i.isBreak) "Back at ${Clock.time(i.slot.end)}" else i.slot.item.subtitle, StationSting.Kind.tune,
            if (i.isBreak) null else i.slot.item.displayTitle)
    }
    var oldKey by remember { mutableStateOf(key) }
    LaunchedEffect(key) {   // the program rolled into its break under the same tune
        if (loaded.value?.key != key) model.spotChanged(null)   // a channel change mid-spot: the spot is gone now
        val old = oldKey
        oldKey = key
        val new = key
        if (old == null || new == null || info == null || old == new || !new.isBreak || old.isBreak || new.tune != old.tune ||
            !(model.settings.trailerBreaks && info.channel.trailerBreaks) || info.channel.isScrambled) return@LaunchedEffect
        showIdent("WE’LL BE RIGHT BACK", "${info.channel.name} · back at ${Clock.time(new.slot.end)}", StationSting.Kind.brk)
    }
    LaunchedEffect(loaded.value) {   // the spot on screen or gone: the remote can skip it, TalkBack says it's an ad
        val l = loaded.value
        // Ended or skipped: off the air now (station / title card), not frozen on its last frame while the next one loads.
        if (l?.spot == true) model.spotChanged {
            if (loaded.value?.key != l.key) return@spotChanged   // a stale end after a channel change must not clear the new one
            loaded.value = Loaded(l.key, null, false, 0.0, null, false)
            handOff = scope.launch { load(model, loaded, l.key, skipSpot = true) }
        }
        else model.spotChanged(null)
    }
    DisposableEffect(Unit) {
        onDispose {
            model.cancelTimer("banner"); model.spotChanged(null); loaded.value = null; model.trailerOnAir = null
            model.stopWatch()
        }
    }
}

private fun wholeSecond(): Instant = Instant.now().truncatedTo(ChronoUnit.SECONDS)

@Composable
private fun stage(info: WatchInfo, current: Loaded?, now: Instant, loaded: MutableState<Loaded?>, ident: Ident?, handOff: (LoadKey, TrailerTries) -> Unit) {
    val model = LocalModel.current
    val t = LocalTheme.current
    val ch = info.channel
    val item = info.slot.item
    val trailerOn = current?.trailer != null || (current == null && model.settings.trailerBreaks && ch.trailerBreaks)
    val tv = item.kind == MediaItem.Kind.episode && !info.isBreak
    val station = info.isBreak && current != null && current.url == null && current.trailer == null   // not while the next trailer is fetched
    val next = info.next
    val tr = current?.trailer ?: (if (info.isBreak && trailerOn) model.breakTrailerCandidate(ch, info.slot) else null)
    val fx = if (tv) 240f else 0f
    val fw = if (tv) 1440f else 1920f
    val window = LocalWindowRect.current
    /** What the player last said about its load: first frame shown, stalled (the loader's cue). */
    var status by remember { mutableStateOf(PlayerStatus()) }
    /** The skips of the load a skip's reload is replacing (`Loaded.seek`): asking the server for the next stream ends the
     *  one that load is playing, so its failure from then on is no news. Always fewer than the model's (the timer's
     *  guard), so no later load has them and nothing needs to clear this. */
    var replacing by remember { mutableStateOf<AppModel.Seek?>(null) }
    /** What the key on screen has left of loading a lost program again by itself. */
    val retries = remember(model.loadKey(info)) { StreamRetries() }
    /** Whether a lost stream is loaded again by the clock (below): a program's, not the demo's loop. Not away (the way back
     *  does it). */
    fun recovers(l: Loaded) = l.trailer == null && !l.spot && !l.loop && !model.backgrounded && model.server != null
    /** The program once more, from where the clock is, under the same key. */
    fun reload(l: Loaded) {
        model.cancelTimer("seek")   // a skip the lost stream did not make: the new one starts from there
        status = PlayerStatus(l.key)   // a file played as it is comes back under the same url: not started yet, nor ended (nor by a late word of the lost stream: `onStatus`)
        loaded.value = Loaded(l.key, null, false, 0.0, null, false)
        handOff(l.key, TrailerTries())
    }
    /** The program's stream failed, or (no url) the request for it: again, without its subtitle, or the stand-by card
     *  (`StreamRetries.failed`). Paused too, or a program held for a call would have nothing left to play when it ends.
     *  `why`: the technical text. The card at once for a refusal, and for the sample's loop once it had played. */
    fun failed(l: Loaded, why: String, started: Boolean = false) {
        when (if (l.error?.tries == false || (started && l.loop)) StreamRetries.Answer.card
            else retries.failed(started, l.offline, late = why == late, tried = model.retriedSlot == l.key.slot, subtitle = l.subtitleRisk)) {
            StreamRetries.Answer.again -> reload(l)
            StreamRetries.Answer.second -> {
                model.retriedSlot = l.key.slot
                val was = status.key
                reload(l); status = status.copy(key = was)   // the loader's caption: still tuning in, if it was
            }
            StreamRetries.Answer.withoutSubtitle -> {   // asks for off, so it can't come back here
                loaded.value = Loaded(l.key, null, false, 0.0, null, false)
                model.dropSubtitles(l.key.slot.item.id)
            }
            StreamRetries.Answer.card -> {
                val title = l.key.slot.item.displayTitle
                val card = l.error ?: StandBy(if (AppModel.noNetwork) StandBy.offline else if (started || retries.used > 0) "$title stopped." else "$title didn’t start.", detail = why)
                loaded.value = Loaded(l.key, null, false, 0.0, null, false, error = card, offline = l.offline)
                model.standBy = card
                // The player never says whether the server was unreachable: look for it anyway (at most once a minute),
                // and reload there if it moved, as `serverFailed` does for the app's own requests.
                if (l.url != null) model.scope.launch { if (model.recoverPlexAddress()) { model.tunes += 1; model.foregroundSerial += 1 } }
            }
        }
    }
    LaunchedEffect(current) {
        val l = current ?: return@LaunchedEffect
        if (l.why != null) failed(l, l.why)
        // The address on screen again, for a stream the server starts anew (a skip's reload to the same second): not started yet.
        else if (l.startsAtOffset && status.key == l.key && status.url == l.url) status = PlayerStatus(l.key)
    }
    /** Whether the picture runs, for the clock of a program started over: its stream's first frame is up and it isn't
     *  waiting for data, or it has played out. A skip's landing counts as running (`AppModel.seekLanded` gives its wait
     *  back). Not a skip's reload on its way (the old picture is up until it is here). A break and channel 99 always run. */
    val runs = info.isBreak || ch.isScrambled || (current?.url != null && status.key == current.key && status.url == current.url &&
        (current.seek == null || current.seek != replacing) && (status.ended || (status.started && (!status.waiting || status.landing))))
    LaunchedEffect(runs, model.pictureRuns) { model.pictureTurned(runs) }   // the model's word too: a tune sets it to no, and channel 99's yes here never changes
    // Each second a program is meant to play: its stream is over long before it is, or has stood still for too long, and is
    // loaded again (`StreamRetries`). A failure comes to `onFail`, but not a stream over with no picture in it: it counts
    // as failed here. Not while a skip's reload is on its way.
    LaunchedEffect(now) {
        val l = loaded.value
        if (l?.url == null || !recovers(l) || model.playback?.paused != false || l.key != model.loadKey(info) || status.key != l.key || status.url != l.url ||
            !(status.started || status.ended) || (l.seek != null && l.seek == replacing)) return@LaunchedEffect
        val left = min(item.runtime, info.slot.duration) - info.position
        // One tried again (`used`) may be past the end of a file shorter than listed: that one runs on to its break.
        if (status.ended && !status.started && left > StreamRetries.early && (retries.used == 0 || model.standBy != null)) failed(l, "The stream was empty.")
        else if (retries.tick(waiting = status.waiting, ended = if (status.ended) left else null)) reload(l)
    }
    // Paused under the stand-by card, before it or since: its stream counts as stale, so Play loads the program again.
    val stopped = current?.error != null && model.playback?.paused == true
    LaunchedEffect(stopped) { model.playback?.let { if (stopped && it.paused) model.playback = it.copy(startedAt = Instant.EPOCH) } }   // still paused: a Play can come before this
    // Nothing to play: tried again by itself, quietly, under the card. A server that gave no answer is asked for a word now
    // and then, and the program loads once it answers; a stream that failed is loaded again, ever later. Paused, Play
    // loads it; away, the way back.
    val card = current?.takeIf { it.error?.tries == true && (model.playback?.paused != true || model.playback?.held == true) }
    LaunchedEffect(card) {
        if (card == null) return@LaunchedEffect
        val wait = if (card.offline) StreamRetries.lookAgain else retries.cardWait()
        while (true) {
            delay((wait * 1000).toLong())
            if (model.backgrounded) continue
            if (card.offline) {
                val server = model.server
                if (server == null) {   // a dropped plain-http link: its address is picked again
                    model.networkChanged()
                    if (model.server == null) model.standBy?.let { model.standBy = model.silent(it.detail) }
                    continue
                }
                try { server.tracks(card.key.slot.item)
                } catch (e: CancellationException) { throw e
                } catch (e: Exception) {
                    if (AppModel.isOffline(e)) {   // it may have moved, and the card says what is wrong by now
                        val why = model.silent(model.serverFailed(e))
                        if (model.standBy != null) model.standBy = why
                        continue
                    }
                }
            }
            reload(card); break
        }
    }
    /** The trailer `l` ended or failed: the break's next one, or the station card when no film is left to try. */
    fun nextTrailer(l: Loaded, tries: TrailerTries) {
        status = PlayerStatus(l.key)   // the same trailer can come round again, under the same url: not started yet
        loaded.value = Loaded(l.key, null, false, 0.0, l.trailer, false)
        handOff(l.key, tries)
    }

    if (ch.isScrambled) {
        ScrambleView((info.slot.start.epochSecond / 60).toInt(), Modifier.at(window), audio = true)
    } else {
        // An episode's art in the TV's old 4:3 on a TV and held upright only: elsewhere all art fills the window.
        Picture(ch.hue, model.server?.backdropURL(tr ?: item), if (Platform.isTV || model.portrait) Modifier.at(fx, 0, fw, 1080) else Modifier.at(window))
        PlayerView(current, Modifier.at(window), onFail = { err, started, k, u, seek ->
            // Same key, url null: no reload; the title, stand-by or station card returns and `sync` stops calling play().
            // Only for what is loaded now: a failure of the last item can land after `loaded` moved on, before `sync`.
            // Nor for a stream a skip's reload is replacing: asking the server for the next one is what ended it.
            val l = loaded.value?.takeIf { it.key == k && it.url == u && (seek == null || seek != replacing) }
            if (l != null && l.url != null && l.spot) {   // the trailers take the break
                model.spotChanged(null); handOff(l.key, TrailerTries())
            } else if (l != null && l.url != null && l.trailer != null) {
                // A trailer that failed or never started: quietly the next one, or the station card. Never a word about a trailer.
                nextTrailer(l, if (started) l.tries.restarted() else l.tries)
            } else if (l != null && l.url != null) failed(l, err, started)
        }, onEnd = { u ->
            val l = loaded.value
            if (l?.trailer == null) model.skipSpot()   // the spot is over (skippable by then): as a skip, the trailers (or the program) take the rest
            else if (l.url != null && l.url == u) nextTrailer(l, l.tries.finished())
        }, onStatus = {
            if (it.url == null || it.url == loaded.value?.url) { status = it; if (it.started) model.standBy = null }   // a picture
        }, onSeek = { reached ->
            // The stream on screen made the skips it owed itself: nothing to ask for. When it cannot, it is asked for
            // again from the new spot, in place (the same key): the old picture stays until the new one is here, with
            // none of the artwork a new tune shows. That reload is pooled, 0.6 s after the last press that missed, and
            // is only for a load that still lacks a skip (a reload that a later press overtook has taken it in), if its
            // program is still the one on screen by then.
            val asked = loaded.value?.key
            if (reached) model.cancelTimer("seek")
            else model.later("seek", seconds = 0.6) {
                val k = loaded.value?.key
                if (k != null && k == asked && k == model.loadKey(model.watchInfo(Instant.now())) && loaded.value?.seek != model.seek) {
                    replacing = loaded.value?.seek
                    handOff(k, TrailerTries())
                }
            }
        }, onLanded = { if (loaded.value?.key == model.loadKey(model.watchInfo(Instant.now()))) model.seekLanded(behind = it) })   // not onto a program tuned to since
        // Paused a while with no press: the program's art (a show's own for an episode) over the paused picture.
        val art = model.pauseArtShown(now)
        val artAlpha by animateFloatAsState(if (art) 1f else 0f, tween(800, easing = EaseInOut), label = "pauseArt")
        val shownArt = remember { arrayOf<Pair<Double, String?>?>(null) }   // fading out: the art that was up, not the next channel's
        if (art) shownArt[0] = ch.hue to model.server?.backdropURL(item)
        shownArt[0]?.let { (hue, url) -> if (artAlpha > 0f) Picture(hue, url, Modifier.at(window).graphicsLayer { alpha = artAlpha }) }
    }
    // On the picture only, under the Late Show banner (Midnight Movie's draws its own boxes) and the pause bar: the cards
    // and chips drawn next keep their own colors. The fade is read in the layer, so it doesn't recompose the stage.
    val scrim = !model.portrait && (if (model.bannerVisible) t.id != ThemeID.MIDNIGHT else model.playback?.paused == true)
    val scrimAlpha = animateFloatAsState(if (scrim) 1f else 0f, tween(250, easing = EaseOut), label = "scrim")
    if (!model.pip && (scrim || scrimAlpha.value > 0f)) BottomScrim { scrimAlpha.value }
    if (!ch.isScrambled) {
        // The design mockup's stand-in for the picture: only while no stream is attached, never over live video.
        if (current?.url == null && (!info.isBreak || trailerOn) && model.standBy == null) {
            Box(Modifier.at(fx + 80, 0, fw - 160, 1080), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Txt((if (info.isBreak) "Trailer" else "Playing from ${model.server?.serverName ?: ""}").uppercase(),
                        t.body(24, FontWeight.SemiBold).copy(color = Color.White.copy(alpha = 0.78f), letterSpacing = 0.2.em))
                    Para(if (info.isBreak) tr?.titleYear ?: ""
                        else if (item.kind == MediaItem.Kind.movie) item.titleYear else item.displayTitle + ": “${item.title}”",
                        t.heading(56, FontWeight.SemiBold).lineSpacing(4f).copy(color = Color.White, textAlign = TextAlign.Center),
                        Modifier.widthIn(max = 1200.dp))
                }
            }
        }
        if (station) {
            Box(Modifier.at(window).background(t.bg))
            Column(Modifier.fillMaxSize().offset(y = (52 - buttonRow(LocalPhonePoint.current)).dp)   // up with the pause bar and the banner
                .graphicsLayer { if (model.portrait) { scaleX = 1.6f; scaleY = 1.6f } },
                verticalArrangement = Arrangement.spacedBy(20.dp, Alignment.CenterVertically),
                horizontalAlignment = Alignment.CenterHorizontally) {
                Txt("${ch.number}", t.heading(220).copy(color = t.accent), Modifier.lineBox(220f))   // CSS line-height: 1
                Txt(t.heading(ch.name), t.heading(80).copy(color = t.ink, letterSpacing = t.headingTracking.em), Modifier.lineBox(80f))
                // What just ended and what's next, so a channel between programs doesn't look broken. Portrait draws the card
                // small, so it keeps the number, name and what's next (Now playing's buttons do the hints).
                Column(Modifier.padding(top = 16.dp), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
                    if (!model.portrait) Para(item.displayTitle + (if (item.kind == MediaItem.Kind.movie) "" else ": “${item.title}”")
                        + (if (model.justEnded(info)) " just ended" else " ended at ${Clock.time(info.slot.start.plusSeconds(item.runtime))}"),
                        t.body(36).copy(color = t.ink, textAlign = TextAlign.Center), Modifier.widthIn(max = 1400.dp))
                    Txt(next?.let { "Next: ${it.item.displayTitle} at ${Clock.time(it.start)}" } ?: "More after this",
                        t.body(36).copy(color = t.mute, textAlign = TextAlign.Center), if (model.portrait) Modifier.widthIn(max = 1150.dp) else Modifier)
                }
                if (!model.portrait) Row(Modifier.padding(top = 24.dp), Arrangement.spacedBy(48.dp), Alignment.CenterVertically) {
                    if (next != null) KeyHint("button.programmable", "play.fill", "Watch ${next.item.displayTitle} now") { model.startNextFromBreak() }
                    if (model.playback?.paused == true) KeyHint("playpause.fill", "play.fill", "Play") { model.togglePause() }   // a paused break: Play goes back to live (togglePause)
                    else KeyHint("playpause.fill", "backward.end.fill", "Watch ${item.displayTitle} again") { model.restartFromBreak() }
                }
            }
        }
        val standBy = model.standBy
        if (standBy != null && !info.isBreak) StandByCard(standBy, info, now)
        val started = SpotOnAir.started
        // Portrait: Now playing's status chip says Ad and its first button skips (PortraitWatch.kt).
        if (current?.spot == true && started != null && !model.pip && !model.portrait) SpotChips(started, now)
        // A stream attached with no first frame yet (the title card covers the fetch before it), or one that stalled.
        // A reload of the program that was on (a skip, Start over, a track change) is buffering, not tuning in. No first
        // frame after `slowTune`: the server is the one keeping it (a transcode that won't start), and the caption says
        // so. Never while paused (the Paused chip says it), nor under the station ident, nor over the stand-by card, which
        // stays up while the program is tried again by itself.
        val s = if (status.key == current?.key && status.url == current?.url) status else PlayerStatus()
        val tuning = current?.url != null && !s.started
        if (ident == null && model.standBy == null && model.playback?.paused != true && (tuning || s.stalled) && !model.showsPictureControls(now)) {   // nor under the picture's buttons
            val same = status.key?.channelID == current?.key?.channelID && status.key?.slot == current?.key?.slot
            // Not over the player stopped for Home (ON_STOP's status: this key, no url): nothing is asked of the server
            // until the return reloads, and a plain-http Plex link's address pick can hold that reload for seconds.
            val slow = tuning && !(status.key == current?.key && status.url == null) && now.secondsSince(current?.attached ?: now) >= slowTune
            Box(Modifier.at(960 - 300, 400 - 250, 600, 500), contentAlignment = Alignment.Center) {   // centred at 960, 400: clear of the banner
                RerunLoader(width = 320f, captions = listOf(if (slow) "Still waiting on the server…" else if (tuning && !same) "Tuning in…" else "Buffering…"), delay = 1.0)
            }
        }
        // Over the loader: a tall card covers its antenna instead of the antenna drawing over the card's lines.
        if (info.isBreak && current?.url != null && current.trailer != null && next != null && !model.pip) {   // trailers only: the spot draws its own UI in that corner
            Box(Modifier.fillMaxSize().padding(end = 72.dp, top = 64.dp), contentAlignment = Alignment.TopEnd) {
                // Portrait draws the stage a fifth of its size: twice as big there, and narrow enough to fit the picture so doubled.
                Column((if (model.portrait) Modifier.widthIn(max = 924.dp) else Modifier)
                    .graphicsLayer { if (model.portrait) { scaleX = 2f; scaleY = 2f; transformOrigin = TransformOrigin(1f, 0f) } }
                    .background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(t.radius.dp)).padding(vertical = 18.dp, horizontal = 26.dp),
                    horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Txt("Coming attractions".uppercase(), t.body(24, FontWeight.Bold).copy(color = t.accent, letterSpacing = 0.16.em))
                    // The film the trailer is for (the one on screen, not a candidate). A long title wraps, not widening the card.
                    Para(current.trailer.titleYear, t.body(30, FontWeight.SemiBold).copy(color = Color.White, textAlign = TextAlign.End),
                        Modifier.widthIn(max = 900.dp), maxLines = 2)
                    if (!model.portrait) {   // portrait: Now playing says when and what's next, and its buttons do this
                        Txt("Back at ${Clock.time(next.start)} with ${next.item.displayTitle}", t.body(30).copy(color = Color.White, textAlign = TextAlign.Start))
                        // Named: "it" under the film's name would read as that film, and this starts the next program.
                        Box(Modifier.padding(top = 10.dp)) { KeyHint("button.programmable", "play.fill", "Watch ${next.item.displayTitle} now") { model.startNextFromBreak() } }
                    }
                }
            }
        }
    }
    // A picture-in-picture window (phones, tablets) shows the picture alone: no chips, rewind, banner or ident card. The
    // static stays: it only follows a flip, and leaving its composition would replay it on the way out of the window.
    if (!model.pip) model.rewind?.let { r -> key(r.started) { RewindEffect(r) } }
    if (model.playback?.paused == true && !model.pip && !model.portrait) {   // portrait: the status chip says Paused
        Row(Modifier.padding(start = 80.dp, top = 72.dp).background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(t.radius.dp))
            .padding(vertical = 18.dp, horizontal = 28.dp), horizontalArrangement = Arrangement.spacedBy(22.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { repeat(2) { Box(Modifier.size(10.dp, 36.dp).background(Color.White)) } }
            Txt("Paused", t.body(32, FontWeight.SemiBold).copy(color = Color.White))
        }
    }
    // Paused with the banner down, its progress bar stays up (portrait: Now playing's panel always has one).
    if (model.playback?.paused == true && !model.bannerVisible && !model.pip && !model.portrait) PauseBar(info, now)
    // .transition(.opacity.combined(with: .offset(y: 14))): the fade's layer is the whole stage, so the Midnight bleed
    // fades with the boxes instead of being clipped to them.
    val shown = animateFloatAsState(if (model.bannerVisible) 1f else 0f, tween(if (t.id == ThemeID.MIDNIGHT) 200 else 250, easing = EaseOut), label = "banner")
    val live = BannerData(info, model, t, now, trailerOn)
    // SwiftUI fades the removed banner out as it last looked; hideBanner clears the focus at the same time.
    val last = remember { arrayOfNulls<BannerData>(1) }
    if (model.bannerVisible) last[0] = live
    if (!model.pip && !model.portrait && (model.bannerVisible || shown.value > 0f)) {   // portrait: Now playing's panel
        Box(Modifier.fillMaxSize().graphicsLayer { alpha = shown.value; translationY = (1 - shown.value) * 14.dp.toPx() }
            .padding(start = 72.dp, end = 72.dp, bottom = 56.dp), contentAlignment = Alignment.BottomCenter) {
            Banner(last[0] ?: live)
        }
    }
    val context = LocalContext.current
    val reduceMotion = remember {
        android.provider.Settings.Global.getFloat(context.contentResolver, android.provider.Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
    if (!model.pip) AnimatedContent(ident, Modifier.at(window), contentKey = { it != null }, label = "ident", transitionSpec = {
        val enter = fadeIn(tween(250, easing = EaseOut)) + (if (reduceMotion) EnterTransition.None else scaleIn(tween(250, easing = EaseOut), initialScale = 0.96f))
        (enter togetherWith fadeOut(tween(400, easing = EaseOut))).using(null)
    }) { id ->
        // Tuning in to a program: its title big, then its year or episode, then the channel; in a break, the channel.
        if (id != null) StationIdentCard(ch.number, id.title ?: ch.name, if (id.title == null) ch.tag else id.sub, id.kicker,
            if (id.title == null) id.sub else listOf(ch.name, ch.tag).filter { it.isNotEmpty() }.joinToString(" · "))
    }
    if (model.flips > 0) key(model.flips) { StaticFlash(Modifier.at(window)) }
}

/** A break trailer's film: "Title (1984)", or the title alone when the year is unknown. */
private val MediaItem.titleYear get() = title + (year?.let { " ($it)" } ?: "")

/** Fetch the stream for `key`: the program at the clock's offset, or for a break the next trailer the server has
 *  (`breakTrailerCandidates`: the guide's film first); none → station card (url null). A trailer that ends or fails
 *  carries on here with its `tries` (`TrailerTries`). */
private suspend fun load(model: AppModel, loaded: MutableState<Loaded?>, key: LoadKey?, skipSpot: Boolean = false, tries: TrailerTries = TrailerTries()) {
    // The last program's progress report ends first if this is no longer it (`endReport`), and the reports land, then the
    // last stream's stop (`stopWatch`), whichever load put them there; then a load cancelled meanwhile goes no further,
    // not even to spend the house spot's turn.
    model.endReport()
    model.reportTail?.join()
    model.watchStop?.let { it.join(); if (model.watchStop === it) model.watchStop = null }
    if (key == null || !currentCoroutineContext().isActive) return
    val ch = model.channel(key.channelID) ?: return
    var result = Loaded(key, null, false, 0.0, null, false)
    if (ch.isScrambled) { model.playbackTracks = emptyList(); loaded.value = result; return }   // channel 99 draws itself
    val server = model.server ?: run {   // dropped: no address of a plain-http link checked out on this network
        if (model.backgrounded || model.pickingFirst) return   // or none asked yet: the way back does, then reloads
        val card = model.silent("Could not connect to the server.")
        loaded.value = result.copy(error = card, offline = true)
        if (!key.isBreak) model.standBy = card
        return
    }
    // Not for a paused player (the sleep timer's pause in a break): the rotation is not spent on an ad nobody sees.
    val spot = if (!skipSpot && (key.isBreak || model.spotOverride) && model.playback?.paused != true) model.dueSpot(ch, key.slot) else null
    if (spot != null) {
        model.playbackTracks = emptyList()
        loaded.value = Loaded(key, spot, false, 0.0, null, false, spot = true)
        return
    }
    if (key.isBreak) {
        model.playbackTracks = emptyList()
        if (model.settings.trailerBreaks && ch.trailerBreaks) {
            val candidates = model.breakTrailerCandidates(ch, key.slot)
            var t = tries
            while (true) {
                val m = t.next(candidates) ?: break
                t = t.adding(m)
                loaded.value = Loaded(key, null, false, 0.0, m, false)   // the title card names it
                try {
                    val src = server.trailer(m, "watch")
                    if (src != null) { result = Loaded(key, src.url, false, 0.0, m, false, tries = t); break }
                } catch (e: CancellationException) { throw e
                } catch (e: Exception) { model.serverFailed(e) }   // a sign-in to check or a server to look for, then the others: no toast for a trailer
                if (!currentCoroutineContext().isActive || model.server == null) return
            }
        }
    } else {
        // Another item: the banner's Audio/Subtitles must not build its pick from the last one's stream indices meanwhile.
        if (loaded.value?.key?.slot?.item?.id != key.slot.item.id) model.playbackTracks = emptyList()
        var offline = false
        var unanswered: IOException? = null
        var refusal: Exception? = null
        var tracks = emptyList<MediaTrack>()
        var from = model.watchInfo(Instant.now())?.position ?: 0.0
        var seek = if (server.kind == ServerKind.demo) null else model.seek   // the skips `from` has in it
        for (first in listOf(true, false)) {   // no answer: once more, a moment later (a network that is just waking up)
            try { tracks = server.tracks(key.slot.item); unanswered = null; offline = false
            } catch (e: CancellationException) { throw e
            } catch (e: Exception) {
                unanswered = e as? IOException; offline = AppModel.isOffline(e)
                if (refused(e)) refusal = e   // the card's: a Plex stream is asked for by the player, which can't tell
            }
            if (first && unanswered != null) delay(3000)
            if (!currentCoroutineContext().isActive) return
            if (model.backgrounded || model.server == null) return   // away, the link may be dropped: the next request would carry the token, maybe to an unchecked address
            if (unanswered == null) break
        }
        model.playbackTracks = tracks
        val sel = model.trackSelection(tracks, key.slot.item.id)
        // The tracks can take a minute, and a live program has moved on by then. A started-over one keeps its place.
        if (model.playback?.mode == Playback.Mode.live && server.kind != ServerKind.demo) {
            from = model.watchInfo(Instant.now())?.position ?: 0.0; seek = model.seek
        }
        val offset = max(0.0, min(from, key.slot.item.runtime))
        try {
            // Still none: the stand-by card, which looks for the server. A stream that came through now would play to the
            // program's end without the viewer's audio and subtitles, and with none to pick.
            (refusal ?: unanswered)?.let { throw it }
            val src = server.playbackSource(key.slot.item, offset, "watch", sel)
            // The demo's fixed sample is shorter than any slot, so it loops instead of seeking.
            result = Loaded(key, src.url, src.startsAtOffset, offset, null, server.kind == ServerKind.demo,
                subtitleInPlaylist = src.subtitleInPlaylist, tracks = sel,
                subtitleRisk = src.subtitleInPlaylist || sel.subtitle is TrackSelection.Subtitle.track,
                subtitle = (sel.subtitle as? TrackSelection.Subtitle.track)?.let { s -> tracks.firstOrNull { it.id == s.id } },
                seek = seek, offline = offline)
        } catch (e: CancellationException) { throw e
        } catch (e: Exception) {
            val line = model.serverFailed(e)
            if (e is IOException) offline = true
            // A refusal, or a sign-in that is out, says why itself, for the viewer.
            val card = if (e is MediaServerError.refused || e is MediaServerError.unauthorized) StandBy(line, tries = false)
                else if (refused(e)) StandBy("${server.kind.displayName} refused this request.", detail = line, tries = false) else if (offline) model.silent(line) else null
            result = result.copy(error = card, why = line, subtitleRisk = sel.subtitle is TrackSelection.Subtitle.track, offline = offline)
            // A refusal never reaches the player, whose failure starts the address search: start it here. A Plex link
            // left on the public or relay address counts as away from home, and the server can refuse it for that.
            if (e is MediaServerError.refused) model.scope.launch { if (model.recoverPlexAddress()) { model.tunes += 1; model.foregroundSerial += 1 } }
        }
    }
    if (!currentCoroutineContext().isActive) return
    if (result.why != null && (model.backgrounded || model.server == null)) return   // away meanwhile, or signed out: the way back reloads
    if (skipSpot && loaded.value?.key != key) return   // the hand-off finished after the viewer had already moved on
    // A skip while the stream was being fetched: it would start where the program was before it. Once more, from where it is.
    if (result.seek != null && result.seek?.n != model.seek.n) return load(model, loaded, key, skipSpot, tries)
    loaded.value = result
    // A fresh stream while paused (a track pick, the subtitle retry, the way back from Home): Play needs no second one.
    model.playback?.let { if (it.paused && result.url != null) model.playback = it.copy(startedAt = Instant.now()) }
}

/** The server refused a request with no sentence for the viewer (`MediaServerError.refused` has one). */
private fun refused(e: Exception) = e is MediaServerError.unauthorized || e is MediaServerError.http && (e.code == 401 || e.code == 403)

/** A stream with no first frame this long after it attached: "Still waiting on the server…". */
private const val slowTune = 15.0
/** What the player says for no first frame in time (`failed` in `stage` tells it from an error). */
private const val late = "The stream didn’t start."

private data class LoadKey(val channelID: String, val slot: Slot, val tune: Int, val isBreak: Boolean)
private fun AppModel.loadKey(info: WatchInfo?) = info?.let { LoadKey(it.channel.id, it.slot, tunes, it.isBreak) }
/** `waiting`: for its stream, its first frame up; `stalled`: that, once it had played. `landing`: a skip's seek is on its
 *  way (`WatchPlayerUIView.sought`). `ended`: the stream is over, wherever the program is. */
private data class PlayerStatus(val key: LoadKey? = null, val url: String? = null, val started: Boolean = false, val stalled: Boolean = false,
                                val waiting: Boolean = false, val landing: Boolean = false, val ended: Boolean = false)
private data class Ident(val kicker: String, val sub: String, val title: String?, val n: Int)
private data class Loaded(
    val key: LoadKey, val url: String?, val startsAtOffset: Boolean, val offset: Double, val trailer: MediaItem?, val loop: Boolean,
    /** What was asked of the server, so the player can finish the subtitle choice (see `WatchPlayerUIView.selectLegible`). */
    val subtitleInPlaylist: Boolean = false, val tracks: TrackSelection = TrackSelection(),
    /** A subtitle track was picked, or the server put its own choice in the playlist (Plex's selected text subtitle): the
     *  one thing a second failure before the first frame is blamed on. The retry's off writes nothing to Plex when the
     *  Settings or the server chose the subtitle (`TrackSelection.bySettings`, which the retry keeps). */
    val subtitleRisk: Boolean = false,
    val subtitle: MediaTrack? = null,
    /** Why there is no stream: the stand-by card, for a program (a break has its station card). */
    val error: StandBy? = null,
    /** The request for the stream failed, with this technical text: `failed` in `stage` says what comes next. */
    val why: String? = null,
    /** The bundled Soyboi spot: plays once, then `onEnd` loads what the key really calls for. */
    val spot: Boolean = false,
    /** In a break, the trailers tried up to this one: its end or failure carries on from them. */
    val tries: TrailerTries = TrailerTries(),
    /** The model's skips (`AppModel.seek`) that `offset` has in it: a later one is the player's to make
     *  (`WatchPlayerUIView.sync`). Null for what no skip moves: a trailer, the spot, the looped sample, a card. */
    val seek: AppModel.Seek? = null,
    /** The server gave one of this load's requests no answer (`AppModel.isOffline`): under its card it is looked for again. */
    val offline: Boolean = false,
    /** When the load got here, its stream with it: the loader's slow-tune caption counts from then. */
    val attached: Instant = Instant.now(),
)

// MARK: - Player

/** One ExoPlayer behind a SurfaceView. The demo sample loops (REPEAT_MODE_ONE, the AVPlayerLooper); programs seek to the
 *  offset unless the server already started the stream there. */
@Composable
private fun PlayerView(loaded: Loaded?, modifier: Modifier, onFail: (String, Boolean, LoadKey?, String?, AppModel.Seek?) -> Unit, onEnd: (String?) -> Unit,
                       onStatus: (PlayerStatus) -> Unit, onSeek: (Boolean) -> Unit, onLanded: (Double) -> Unit) {
    val model = LocalModel.current
    // Another app took the audio for good (Alexa, a music app): ExoPlayer has stopped, so the model pauses too, as
    // Play/Pause does. Otherwise the banner says live over a frozen picture and the next `sync` would take the audio back.
    AndroidView(factory = { WatchPlayerUIView(it).apply {
            // Not while away: the player hears of it for as long as it lives, and the way back rejoins the clock.
            onFocusLoss = {
                model.audioInterrupted(false, resume = false)   // held for a call: the audio it would play on with is gone for good
                if (!model.backgrounded && model.playback?.paused == false) {
                    model.togglePause()
                    if (model.overlay != null) model.hideBanner()   // Program info is up: the pause's banner would be stranded under it
                }
            }
            // A call, an alarm or the assistant took the audio for a while (or refuses it), or the player plays again: the
            // model holds the program for as long.
            onInterruption = { began -> model.audioInterrupted(began) }
            tunes = { model.tunes }
        } },
        modifier = modifier, onRelease = { it.stop() },
        update = {
            it.onFail = onFail; it.onEnd = onEnd; it.onStatus = onStatus; it.onSeek = onSeek; it.onLanded = onLanded
            it.lifted = (model.playback?.paused == true || model.bannerVisible) && !model.portrait && !model.pip   // clear of the pause bar and the banner (no bar or banner in portrait or PiP)
            // Read here, not passed in: this block also runs by itself when the model changes, ahead of the recomposition,
            // and the last composition's word would play over a pause just made. Held for a call is not paused as far as
            // the player goes: it stays asked to play, and its playing ends the hold.
            it.sync(loaded, model.playback?.let { p -> p.paused && !p.held } ?: false, model.playback?.held == true, model.seek)
        })
}

@OptIn(markerClass = [UnstableApi::class])
private class WatchPlayerUIView(context: Context) : ViewGroup(context) {
    /** URLRequest's 60 s timeout, not ExoPlayer's 8 s: a server starting a burned-in-subtitle transcode at an offset
     *  (Emby, after Home and back) takes longer than that for the first segment, and AVPlayer waits for it. */
    private var player: ExoPlayer? = ExoPlayer.Builder(context).setMediaSourceFactory(DefaultMediaSourceFactory(
        DefaultDataSource.Factory(context, DefaultHttpDataSource.Factory().setConnectTimeoutMs(60_000).setReadTimeoutMs(60_000))))
        // Plays once half a second is buffered, not 2.5 s (as the guide's preview): AVPlayer starts as soon as it can keep
        // up. Against an Emby server in testing it reached READY ~0.6 s sooner on average, with no rebuffering in 35 s.
        // The buffer has a size too, a sixth of the normal heap (32 MB where that is 192 MB, as on the Google TV
        // emulator). ExoPlayer's own limit is 144 MB, and its 50 s of a film the server copies at 12 to 25 Mbps are 80 to
        // 160 MB, there within seconds of the tune (a copy is sent far faster than it plays). With the library in memory
        // that was the whole heap: an OutOfMemoryError in the loader, or at the next key press. The segment on its way
        // when the size is reached still comes in, so the buffer peaks one segment above it. On that heap 50 s are still
        // held up to 5 Mbps, and 10 to 25 s at 25 Mbps. The guide's preview needs none: its stream is capped at 4 Mbps,
        // 22 MB measured for its 50 s.
        // ponytail: with a segment larger than the size, nothing more is loaded until the decoder has read its way down
        // to it. Tuned or skipped into such a segment's last half second on a decoder near real time, that can outlast
        // the 4 s after which ExoPlayer gives up ("stuck buffering": the program is loaded again, `StreamRetries`).
        // Not seen, and it takes some 60 Mbps on a 192 MB heap. If it shows, let loading go on once under half a second
        // has been ahead for 3 s.
        .setLoadControl(DefaultLoadControl.Builder().setBufferDurationsMs(DefaultLoadControl.DEFAULT_MIN_BUFFER_MS,
            DefaultLoadControl.DEFAULT_MAX_BUFFER_MS, 500, DefaultLoadControl.DEFAULT_BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_MS)
            .setTargetBufferBytes((AppModel.heapBytes / 6).toInt()).build())
        // Holds audio focus while it plays, so Alexa or a music app started over it pauses or ducks the program instead
        // of playing on top (Amazon's test 2a.18; Android TV expects it too). The guide's muted preview needs none.
        .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(), true)
        // Headphones pulled or a Bluetooth speaker gone: pauses instead of playing on from the phone's speaker.
        .setHandleAudioBecomingNoisy(true)
        .build()
    /** A SurfaceView, not a TextureView: frames go straight to the compositor (HWC overlay on a TV) instead of through
     *  the app's GPU pass every frame, and HDR/tunneled output stay possible. It punches a hole in the window, so the
     *  shutter, captions and every Compose layer drawn after it (banner, ident, static) sit on top of the video. */
    private val surface = SurfaceView(context)
    /** Black over the old frame from a reload until the new stream's first one (AVPlayerLayer shows nothing in between).
     *  Only while a stream is attached: with none, the Picture backdrop and title card show through, as in Swift. */
    private val shutter = View(context).apply { setBackgroundColor(android.graphics.Color.BLACK); visibility = GONE }
    /** The subtitle text AVPlayerLayer draws on its own; a bare SurfaceView has no subtitle renderer. */
    private val captions = TextView(context).apply { setTextColor(android.graphics.Color.WHITE); gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL }
    /** The device's caption style (Accessibility, Captions), which AVPlayer follows by itself: its colours, typeface and
     *  size while captions are on there, as the player's own subtitle view does. Read as each cue is drawn (the size at
     *  each layout). */
    private val captioning = context.getSystemService(CaptioningManager::class.java)
    /** Paused or with the banner up: the subtitles rise to 39% up the picture, clear of the pause bar and the banner and of
     *  the dark part of `BottomScrim` under them, as the web's do. */
    var lifted = false
        set(v) { if (field != v) { field = v; requestLayout() } }
    private var aspect = 0f
    /** A stream is attached (see `sync`). Without one the surface is laid out off the screen, not hidden: INVISIBLE
     *  would destroy it, and every channel flip would pay for a new one. */
    private var attached = false
    private var key: LoadKey? = null
    private var url: String? = null
    /** The spot's or a trailer's item while it plays; its end (and only its end) calls `onEnd`, with its url. */
    private var endItem: ExoItem? = null
    /** The load whose in-playlist subtitle is still to be picked, once the first frame shows and the player knows the text tracks. */
    private var legible: Loaded? = null
    /** The current item has rendered its first frame. */
    private var started = false
    /** It has played since: only then is buffering a stall (a slow tune's first frame can render before playback starts). */
    private var played = false
    /** Between the activity's ON_STOP and ON_START: the player was stopped and `sync` must not restart it. */
    private var stopped = false
    /** `model.tunes` at the last ON_STOP: no load from before it is prepared again, whether on screen then or still on its
     *  way (its URL may carry the token, and a plain-http Plex link's return holds `loaded` until its address checks
     *  out). The return's reload bumps tunes. */
    private var stoppedTune = -1
    /** The model's tune count (PlayerView sets it). */
    var tunes: () -> Int = { 0 }
    private var owner: LifecycleOwner? = null
    /** A failure's text, whether the first frame had shown, and the key, url and skips (`Loaded.seek`) it was loaded for. */
    var onFail: ((String, Boolean, LoadKey?, String?, AppModel.Seek?) -> Unit)? = null
    var onEnd: ((String?) -> Unit)? = null
    /** The first frame showed, or the stream stalled, got going again or ended. */
    var onStatus: ((PlayerStatus) -> Unit)? = null
    /** Whether the stream on screen made the skips it owed itself (see `sync`). */
    var onSeek: ((Boolean) -> Unit)? = null
    /** A skip's seek is over and the picture runs again, so many seconds further behind the model's clock than before. */
    var onLanded: ((Double) -> Unit)? = null
    /** For the landing: where the last skip sent the picture (ms, -1 when none), and since when (elapsedRealtime, 0 when
     *  not) the model's clock has run with that landing still to come (paused or held for a call, it stands still too). */
    private var sought = -1L
    private var seekBegan = 0L
    /** Counts a skip's seeks: only the newest is watched (see `sync`). */
    private var seeks = 0
    /** The model's skips (`AppModel.seek`) the picture has in it: the load's own (`loadSeek`), then every one the stream
     *  followed. Null while nothing on screen follows them. `seekAsked`: the last press a miss was reported for (once each). */
    private var seekSeen: AppModel.Seek? = null
    private var loadSeek: AppModel.Seek? = null
    /** The load on screen, by when it got here (`Loaded.attached`). */
    private var loadedAt: Instant? = null
    private var seekAsked = 0
    private fun report() {
        val waiting = player?.playbackState == Player.STATE_BUFFERING
        onStatus?.invoke(PlayerStatus(key, url, started, played && waiting, waiting, landing = sought >= 0, ended = player?.playbackState == Player.STATE_ENDED))
    }
    /** The audio focus is lost for good, or the output went away (headphones pulled): ExoPlayer has stopped playing, and
     *  the model must pause with it or the next `sync` resumes. */
    var onFocusLoss: (() -> Unit)? = null
    /** The audio focus is lost for a while and ExoPlayer holds itself, or is refused (true: a call, an alarm, the
     *  assistant), or the player is playing (false). */
    var onInterruption: ((Boolean) -> Unit)? = null
    /** `sync` last asked for the player paused. */
    private var wantsPause = true
    /** playWhenReady before its last change (the listener): true then false is the system stopping a playing player. */
    private var wasPlayWhenReady = false
    /** A request for the audio was refused, which only a call does: asked again every second until the call lets go
     *  (ExoPlayer never asks twice by itself). */
    private val again = Runnable { if (!wantsPause && !stopped && player?.playWhenReady == false) ask() }
    /** No first frame by then counts as a failure: `StreamRetries.subtitleStart` after a program with a subtitle risk loads
     *  (a burn-in that never starts), `TrailerTries.startTimeout` after a trailer does (the next one takes over). */
    private val watchdog = Runnable { onFail?.invoke(late, false, key, url, loadSeek) }
    /** When `sync` last reloaded (elapsedRealtime): a first frame rendered before it is the last item's, queued on its way here. */
    private var reloadedAt = 0L
    /** The item `sync` last set: a first frame counts only when its event belongs to it (a stale one in the instant between
     *  reloadedAt and the playback thread's stop() would otherwise pass the time check). */
    private var loadedItem: ExoItem? = null
    private var loadSerial = 0

    private val firstFrame = object : AnalyticsListener {
        override fun onRenderedFirstFrame(eventTime: AnalyticsListener.EventTime, output: Any, renderTimeMs: Long) {
            val window = if (eventTime.timeline.isEmpty) null else eventTime.timeline.getWindow(eventTime.windowIndex, androidx.media3.common.Timeline.Window())
            if (renderTimeMs < reloadedAt || window?.mediaItem != loadedItem) return
            shutter.visibility = View.GONE; removeCallbacks(watchdog)
            if (!started) { started = true; player?.let { selectLegible(it.currentTracks) }; report() }
        }
    }

    private val listener = object : Player.Listener {
        override fun onPlayerError(error: PlaybackException) { landed(over = true); onFail?.invoke(error.avText(), started, key, url, loadSeek) }
        // tvOS: only an AVPlayer that is actually playing holds off the screensaver (not a paused, stalled or failed one).
        // Playing ends a hold (below): after the transient loss, or after the reload on the way back from the call's screen.
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            keepScreenOn = isPlaying
            if (!isPlaying) return
            played = true; onInterruption?.invoke(false); landed()
        }
        // The output gone (always passed on: a held program must not play on from the speaker), or the audio taken for
        // good from a player that was asked to play. A request that is refused comes with the same reason, not playing
        // before or after: that one is `ask`'s, and holds the program instead.
        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            if (!playWhenReady && (reason == Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_BECOMING_NOISY ||
                    (wasPlayWhenReady && reason == Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS))) onFocusLoss?.invoke()
            wasPlayWhenReady = playWhenReady
        }
        // A transient loss of the audio focus: ExoPlayer holds itself and plays on by itself when the focus is back,
        // behind the clock unless the model held the program for as long. A held player is never paused (PlayerView
        // passes it as playing): paused, it could not tell the focus coming back from the focus going for good.
        override fun onPlaybackSuppressionReasonChanged(reason: Int) {
            if (reason == Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS) onInterruption?.invoke(true)
        }
        override fun onPlaybackStateChanged(playbackState: Int) {
            if (started || playbackState == Player.STATE_ENDED) report()   // a stall, playing again, or over
            val s = endItem ?: return
            if (playbackState == Player.STATE_ENDED && player?.currentMediaItem == s) {
                endItem = null
                if (started) onEnd?.invoke(url) else onFail?.invoke(late, false, key, url, loadSeek)   // no picture in it
            }
        }
        override fun onVideoSizeChanged(videoSize: VideoSize) {
            // UNKNOWN (between items) keeps the last aspect: the shutter covers the picture then, and the surface isn't resized twice per flip.
            if (videoSize.width == 0 || videoSize.height == 0) return
            aspect = videoSize.width * videoSize.pixelWidthHeightRatio / videoSize.height
            requestLayout()
        }
        override fun onTracksChanged(tracks: Tracks) { selectLegible(tracks) }
        override fun onCues(cueGroup: CueGroup) {
            // ponytail: text cues only, bottom-centred, in the device's caption colours and typeface (`captioning`) or white on
            // black; its edge and window styles, PGS and positioned cues need media3-ui's SubtitleView.
            val style = captioning?.takeIf { it.isEnabled }?.userStyle
            val sb = SpannableStringBuilder()
            cueGroup.cues.mapNotNull { it.text }.forEachIndexed { i, s -> if (i > 0) sb.append('\n'); sb.append(s) }
            val back = style?.takeIf { it.hasBackgroundColor() }?.backgroundColor ?: android.graphics.Color.BLACK
            if (sb.isNotEmpty()) sb.setSpan(BackgroundColorSpan(back), 0, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            captions.setTextColor(style?.takeIf { it.hasForegroundColor() }?.foregroundColor ?: android.graphics.Color.WHITE)
            captions.typeface = style?.typeface
            captions.text = sb
        }
    }

    /** Off to the Home screen: the server's stream is stopped (AppModel.enteredBackground), so stop the player too and
     *  forget what it had; back in front, `returnedToForeground` bumps `tunes` and the next `sync` loads afresh. */
    private val lifecycle = LifecycleEventObserver { _, e ->
        when (e) {
            Lifecycle.Event.ON_STOP -> {
                if (key != null) onStatus?.invoke(PlayerStatus(key))   // the picture is gone: "Buffering…" over the black until the reload
                stopped = true; stoppedTune = tunes(); key = null; url = null; endItem = null; legible = null; started = false; played = false; removeCallbacks(watchdog); removeCallbacks(again)
                seekSeen = null; loadSeek = null; sought = -1L; seekBegan = 0L   // nothing on screen follows a skip until the way back has loaded
                player?.stop(); player?.clearMediaItems(); shutter.visibility = View.VISIBLE; captions.text = null
            }
            Lifecycle.Event.ON_START -> stopped = false
            else -> {}
        }
    }

    init {
        isFocusable = false; descendantFocusability = FOCUS_BLOCK_DESCENDANTS   // the remote's keys stay with MainActivity
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        addView(surface); addView(shutter); addView(captions)
        player?.setVideoSurfaceView(surface)
        player?.addListener(listener)
        player?.addAnalyticsListener(firstFrame)
    }

    /** Taps on the picture reach WatchScreen (Play/Pause), never this view. */
    override fun dispatchTouchEvent(ev: MotionEvent) = false

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        owner = findViewTreeLifecycleOwner()?.also { it.lifecycle.addObserver(lifecycle) }
    }
    override fun onDetachedFromWindow() {
        owner?.lifecycle?.removeObserver(lifecycle); owner = null
        super.onDetachedFromWindow()
    }

    /** resizeAspect: the picture (and its subtitles) fitted into the view, centred; the rest is the view's background. */
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = MeasureSpec.getSize(heightMeasureSpec)
        setMeasuredDimension(w, h)
        var vw = w
        var vh = h
        if (aspect > 0 && h > 0) { if (w.toFloat() / h > aspect) vw = (h * aspect).roundToInt() else vh = (w / aspect).roundToInt() }
        val textSize = vh * 0.0533f * (captioning?.takeIf { it.isEnabled }?.fontScale ?: 1f)   // ExoPlayer's default caption size, a fraction of the picture height, at the device's caption scale
        if (captions.textSize != textSize) captions.setTextSize(TypedValue.COMPLEX_UNIT_PX, textSize)
        captions.setPadding(vw / 10, 0, vw / 10, (vh * (if (lifted) 0.39f else 0.08f)).roundToInt())
        val ws = MeasureSpec.makeMeasureSpec(vw, MeasureSpec.EXACTLY)
        val hs = MeasureSpec.makeMeasureSpec(vh, MeasureSpec.EXACTLY)
        for (i in 0 until childCount) getChildAt(i).measure(ws, hs)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        for (i in 0 until childCount) {
            val c = getChildAt(i)
            // Off to the right, farther than any screen is wide.
            val x = (r - l - c.measuredWidth) / 2 + (if (c === surface && !attached) 100_000 else 0)
            val y = (b - t - c.measuredHeight) / 2
            c.layout(x, y, x + c.measuredWidth, y + c.measuredHeight)
        }
    }

    /** A skip's seek is over and the picture runs again: the model hears how much further behind its clock the picture is
     *  than before the skip (`AppModel.seekLanded`): as long as it stood still, less what it came back ahead of where it
     *  was sent (a stream the server starts anew begins at a key frame). `over`: no picture came of it (too late, or the
     *  stream failed), so all the time it stood. */
    private fun landed(over: Boolean = false) {
        val to = sought
        if (to < 0) return
        val stood = if (seekBegan != 0L) (android.os.SystemClock.elapsedRealtime() - seekBegan) / 1000.0 else 0.0
        sought = -1L; seekBegan = 0L
        onLanded?.invoke(if (over) stood else stood - ((player?.currentPosition ?: to) - to) / 1000.0)
    }

    fun sync(l: Loaded?, paused: Boolean, held: Boolean, seek: AppModel.Seek) {
        val player = player ?: return
        if (stopped || (l != null && l.key.tune <= stoppedTune)) return
        // Same key, new url: the spot handing over, a failed stream cleared, a skip's reload. The same url with other
        // skips in it is a reload too (Plex's url for the same whole second, a plain file's always). A stream the server
        // starts is started again, picture or not: asking Plex for a stream ends the one it was sending under that
        // session (its segments are 404 from the next /decision on, seen on PMS 1.43). So is a file that has failed
        // (the screen was not told while its reload was on the way): a seek alone leaves ExoPlayer idle.
        val anew = l?.url != null && l.seek != loadSeek
        // The same url and skips from another load: a trailer's next round, a lost program once more. The screen without a
        // stream in between never gets here when the server answers within a frame.
        val replay = l?.url != null && !anew && l.attached != loadedAt
        if (l?.key != key || l?.url != url || replay || (anew && (l?.startsAtOffset == true || player.playerError != null))) {
            loadedAt = l?.attached; loadSeek = l?.seek; seekSeen = l?.seek; sought = -1L; seekBegan = 0L
            key = l?.key; url = l?.url; endItem = null; legible = null; started = false; played = false; removeCallbacks(watchdog); removeCallbacks(again)
            reloadedAt = android.os.SystemClock.elapsedRealtime(); loadedItem = null
            // stop(), not just clearMediaItems(): it releases the decoder. A kept one is reused for the next item, and on a
            // smaller picture (taller → wider) the Google TV emulator's decoder showed the new frames at the top of the old-size
            // buffer with a band of the last program under them (crop ignored). AVPlayer starts every item afresh too.
            player.pause(); player.stop(); player.clearMediaItems(); player.repeatMode = Player.REPEAT_MODE_OFF
            shutter.visibility = VISIBLE; captions.text = null
            val u = l?.url
            if (l != null && u != null) {
                // Its own media id per load: MediaItem equality is by content, and the same URL reloads under a new key
                // (direct play, the demo sample, the spot) or the same one (a skip's reload), which the first-frame check
                // above must tell apart.
                val item = ExoItem.Builder().setUri(u).setMediaId("load-${++loadSerial}").build()
                loadedItem = item
                selectLegible(l)
                if (l.loop) { player.repeatMode = Player.REPEAT_MODE_ONE; player.setMediaItem(item) }
                else {
                    player.setMediaItem(item, if (!l.startsAtOffset && l.offset > 0) (l.offset * 1000).toLong() else 0L)
                    if (l.spot || l.trailer != null) endItem = item
                    if (l.trailer != null) postDelayed(watchdog, (TrailerTries.startTimeout * 1000).toLong())
                    else if (!l.spot && l.subtitleRisk) postDelayed(watchdog, (StreamRetries.subtitleStart * 1000).toLong())
                }
                player.prepare()
            }
        }
        // Otherwise a plain file: nothing to load, only to seek (one that has played out plays again from there).
        else if (anew) {
            loadedAt = l.attached; loadSeek = l.seek; seekSeen = l.seek; sought = -1L; seekBegan = 0L
            player.seekTo((l.offset * 1000).toLong())
        }
        // Skips (`AppModel.skip`) the picture does not have yet: it moves as far as the program did, inside the stream on
        // screen. From where the picture is, not from the model's clock, which a slow start leaves ahead of it. Not
        // before the first frame (where the item stands is not known until then), nor in a stream paused so long that
        // the server has likely dropped it. What cannot be done is still owed: looked at again at the next update, and
        // the stream is asked for again from the new spot meanwhile (`onSeek(false)`).
        // ponytail: the stream's own seekable range is trusted. Plex lists the whole film however far in it was started,
        // and serves what lies before that point too (seen on PMS 1.43). A server that lists what it cannot serve costs
        // the 10 s wait below before the stream is asked for again; if one does, miss at once before `l.offset` there.
        val seen = seekSeen
        if (seen != null && seek.n != seen.n) {
            var reaches = false
            if (started && !seek.stale && player.currentMediaItem != null) {
                val at = max(0L, player.currentPosition + ((seek.moved - seen.moved) * 1000).toLong())   // the spot a seek still on its way is going to, if any
                reaches = player.isCurrentMediaItemSeekable && player.duration != C.TIME_UNSET && at < player.duration
                if (reaches) {
                    seekSeen = seek; sought = at
                    player.seekTo(at)
                    // Still buffering after 10 s, the server is not serving that part, or has dropped the stream while it
                    // played: a miss after all, and the stream is asked for again (Swift's `go`). Nor has the picture landed
                    // then: the model's clock gets back the time it has run with it, and stands until the picture runs.
                    val item = loadedItem
                    val mine = ++seeks
                    postDelayed({
                        if (seeks == mine && loadedItem === item && this.player?.playbackState == Player.STATE_BUFFERING) {
                            landed(over = true); report(); onSeek?.invoke(false)
                        }
                    }, 10_000)
                }
            }
            if (reaches || seekAsked != seek.n) {
                if (!reaches) seekAsked = seek.n
                post {   // not from inside the view update
                    if (reaches) report()   // the picture is landing: it counts as running, a stalled one too
                    onSeek?.invoke(reaches)
                }
            }
        }
        // Black letterbox/pillarbox bars once a stream is attached; the Picture backdrop shows through until then.
        val attached = l?.url != null
        if (attached != this.attached) { this.attached = attached; requestLayout() }
        if (!attached) shutter.visibility = GONE
        setBackgroundColor(if (attached) android.graphics.Color.BLACK else android.graphics.Color.TRANSPARENT)
        if (!attached) return
        wantsPause = paused
        if (paused || held) seekBegan = 0L else if (sought >= 0 && seekBegan == 0L) seekBegan = android.os.SystemClock.elapsedRealtime()
        if (paused) { removeCallbacks(again); player.pause() }
        else if (!player.playWhenReady) ask()
        // Asked to play while ExoPlayer still holds itself for a call (Play pressed during it): the hold again, or the
        // model would run on ahead of the picture until the call is over. Looked at again when it runs: the call may be
        // over by then, or this may be the last channel's stream (a tune runs this block before its own recomposition).
        else if (player.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS) {
            val tune = key?.tune
            post { if (tune == tunes() && this.player?.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS) onInterruption?.invoke(true) }
        }
        // ponytail: no drift correction after a stall; the picture may lag the banner's clock. Add a periodic resync if it shows.
    }

    /** The servers carry a chosen subtitle as an HLS text rendition: pick it by its name (the server's DisplayTitle),
     *  else by its language (as forced as the pick first), else the only one there is (Plex sends one, named "Default"),
     *  else none. Plex's own choice under Auto comes the same way: its one rendition. "Off" or a burned-in pick keeps
     *  text off; Auto with nothing in the playlist leaves the player's default alone. Text stays off until the first
     *  frame, Plex's own choice included: a selected rendition whose first segment
     *  the server holds (Emby: 4–12 s, 30–88 s cold) must never hold back the picture. The parameters outlive the item
     *  here (an AVPlayerItem starts fresh), so every load resets them first. AVPlayer's own default shows forced
     *  subtitles only; ExoPlayer would also turn on a track flagged DEFAULT, so that flag is ignored. */
    private fun selectLegible(l: Loaded) {
        val p = player ?: return
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon().clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setIgnoredTextSelectionFlags(C.SELECTION_FLAG_DEFAULT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, l.tracks.subtitle != TrackSelection.Subtitle.auto || l.subtitleInPlaylist).build()
        legible = l.takeIf { it.subtitleInPlaylist }
    }

    private fun selectLegible(tracks: Tracks) {
        val l = legible ?: return
        val want = l.subtitle   // null: the server's own choice
        val p = player ?: return
        if (!started) return
        val all = tracks.groups.filter { it.type == C.TRACK_TYPE_TEXT }.flatMap { g -> (0 until g.length).map { g to it } }
        if (all.isEmpty()) return   // not loaded yet
        legible = null
        val code: String? = want?.language?.let { languageCode(MediaTrack.terminology(it) ?: it) }
        val lang = all.filter { (tg, ti) -> code != null && tg.getTrackFormat(ti).language?.let(::languageCode) == code }
        val asForced = lang.filter { (tg, ti) -> ((tg.getTrackFormat(ti).selectionFlags and C.SELECTION_FLAG_FORCED) != 0) == want?.isForced }
        val pick: Pair<Tracks.Group, Int> = all.firstOrNull { (tg, ti) -> want != null && tg.getTrackFormat(ti).label == want.title }
            ?: asForced.firstOrNull() ?: lang.firstOrNull() ?: all.singleOrNull() ?: return   // the only one there is, else nothing
        val (g, i) = pick
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .setOverrideForType(TrackSelectionOverride(g.mediaTrackGroup, i)).build()
    }

    /** What AVPlayerItem.error.localizedDescription says for the same failure: URLError's wording for the network (as
     *  AppModel.serverFailed words it), AVFoundation's "Cannot Decode" / "Cannot Open" for media it can't play. */
    private fun PlaybackException.avText(): String {
        for (e in generateSequence<Throwable>(this) { it.cause }) when (e) {
            is UnknownHostException -> return "A server with the specified hostname could not be found."
            is SocketTimeoutException -> return "The request timed out."
            is ConnectException, is NoRouteToHostException -> return "Could not connect to the server."
            is SocketException -> return "The network connection was lost."
            is HttpDataSource.InvalidResponseCodeException -> return "Server returned ${e.responseCode}"
        }
        return when (errorCode) {
            in 4000..4999 -> "Cannot Decode"   // ERROR_CODE_DECODER_INIT_FAILED … DECODING_FORMAT_UNSUPPORTED
            in 3000..3999 -> "Cannot Open"     // ERROR_CODE_PARSING_*
            else -> "The operation could not be completed"
        }
    }

    /** "eng" / "en" / "en-US" → "en": ISO 639-2 and -1 compare equal, like the Swift alpha3 match. */
    private fun languageCode(code: String): String = (Util.normalizeLanguageCode(code) ?: code).substringBefore('-')

    /** Asks ExoPlayer to play. Refused, the model holds the program as for any call, and `again` asks until it plays.
     *  Never a stream of an older tune: it is about to be replaced, and the block that calls `sync` can run once with
     *  the last stream after the model has moved on (a tune away from a paused program would start it for a frame). */
    private fun ask() {
        val p = player ?: return
        removeCallbacks(again)
        if (key?.tune != tunes()) return
        p.play()
        if (!p.playWhenReady) { post { onInterruption?.invoke(true) }; postDelayed(again, 1000) }
    }

    fun stop() {
        removeCallbacks(watchdog); removeCallbacks(again)
        owner?.lifecycle?.removeObserver(lifecycle); owner = null
        player?.removeListener(listener); player?.release(); player = null
    }
}

// MARK: - Picture backdrop

/** Hue gradient (the prototype's `wv.bg`) with the item's backdrop on top while the stream loads or is absent. */
@Composable
private fun Picture(hue: Double, art: String?, modifier: Modifier) {
    Box(modifier.clipToBounds().drawBehind {
        drawRect(Brush.radialGradient(0f to channelColor(hue, 0.42, 0.09), 0.55f to channelColor(hue, 0.2, 0.05), 1f to channelColor(hue, 0.1, 0.02),
            center = Offset(size.width * 0.3f, size.height * 0.25f), radius = 1700.dp.toPx()))
    }.drawWithContent {
        drawContent()
        drawRect(Brush.radialGradient(0.45f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.5f), center = center, radius = 1100.dp.toPx()))
    }) {
        RemoteImage(art, Modifier.fillMaxSize(), ContentScale.Crop)
    }
}

// MARK: - Static

/** One 220×220 grey noise tile (the prototype's feTurbulence tile, grayscale, contrast 1.6), built once. */
private val noiseTile: ImageBitmap by lazy {
    val n = 220
    val px = IntArray(n * n) { val g = Random.nextInt(13, 192); (0xff shl 24) or (g shl 16) or (g shl 8) or g }
    Bitmap.createBitmap(px, n, n, Bitmap.Config.ARGB_8888).asImageBitmap()
}

/** ~0.5 s of noise fading out on channel change (the prototype's rbStatic), re-created per `flips`. */
@Composable
internal fun StaticFlash(modifier: Modifier = Modifier) {
    val opacity = remember { Animatable(1f) }
    val context = LocalContext.current
    // Animations off: a 0.2 s crossfade from black instead of the noise (the iOS handoff's Reduce Motion rule).
    val reduceMotion = remember {
        android.provider.Settings.Global.getFloat(context.contentResolver, android.provider.Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
    // ponytail: one linear fade instead of the prototype's 5 stepped grain shifts; add keyframes if the steps matter.
    LaunchedEffect(Unit) { opacity.animateTo(0f, tween(if (reduceMotion) 200 else 500, easing = LinearEasing)) }
    Canvas(modifier.fillMaxSize().graphicsLayer { alpha = opacity.value }) {
        if (reduceMotion) { drawRect(Color.Black); return@Canvas }
        val s = 220.dp.roundToPx()
        for (y in 0 until size.height.toInt() step s) for (x in 0 until size.width.toInt() step s)
            drawImage(noiseTile, dstOffset = IntOffset(x, y), dstSize = IntSize(s, s), filterQuality = FilterQuality.None)
    }
}

// MARK: - Rewind

/** Start over on the program on screen, as a VCR rewinding its tape: two bands of static rolling up the picture (none
 *  with animations off), and the OSD's ◀◀ REW over a counter running back to 0:00:00 (eased, 1.1 s), then a fade. */
@Composable
private fun RewindEffect(r: AppModel.Rewind) {
    val context = LocalContext.current
    val reduceMotion = remember {
        android.provider.Settings.Global.getFloat(context.contentResolver, android.provider.Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
    val t by produceState(0.0) { while (true) { withFrameNanos { }; value = ChronoUnit.MILLIS.between(r.started, Instant.now()) / 1000.0 } }
    val left = 1 - (1 - min(1.0, t / 1.1)).pow(3)   // ease-out
    val s = (r.from * (1 - left)).roundToInt()
    val window = LocalWindowRect.current
    Box(Modifier.at(window).graphicsLayer { alpha = ((AppModel.Rewind.length - t) / 0.25).coerceIn(0.0, 1.0).toFloat() }) {
        if (!reduceMotion) Canvas(Modifier.fillMaxSize().graphicsLayer { alpha = 0.85f }) {
            val tile = 220.dp.roundToPx(); val bandH = 90.dp.toPx()
            for (k in 0..1) {   // 90 tall, up the screen every 0.7 s, shaking sideways
                val y = ((size.height + bandH) * (1 - (t / 0.7 + k * 0.55) % 1.0)).toFloat() - bandH
                clipRect(top = y, bottom = y + bandH) {
                    val ox = Random.nextInt(-tile, 0); val oy = Random.nextInt(-tile, 0)
                    for (yy in (y.toInt() + oy) until (y + bandH).toInt() step tile) for (x in ox until size.width.toInt() step tile)
                        drawImage(noiseTile, dstOffset = IntOffset(x, yy), dstSize = IntSize(tile, tile), filterQuality = FilterQuality.None)
                }
            }
        }
        val osd = TextStyle(color = Color.White, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Bold, fontSize = 56.sp,
            shadow = Shadow(Color.Black.copy(alpha = 0.7f), with(LocalDensity.current) { Offset(3.dp.toPx(), 3.dp.toPx()) }, 0f))
        Column(Modifier.stageIn(window).wrapContentSize(Alignment.TopEnd).padding(end = 96.dp, top = 72.dp), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Canvas(Modifier.size(64.dp, 40.dp)) {   // SF Symbol backward.fill at 56 pt, with the text's shadow
                    val w = size.width / 2; val h = size.height
                    val glyph = Path().apply { for (x0 in listOf(0f, w)) { moveTo(x0 + w, 0f); lineTo(x0, h / 2); lineTo(x0 + w, h); close() } }
                    translate(3.dp.toPx(), 3.dp.toPx()) { drawPath(glyph, Color.Black.copy(alpha = 0.7f)) }
                    drawPath(glyph, Color.White)
                }
                Txt("REW", osd)
            }
            Txt("%d:%02d:%02d".format(s / 3600, s / 60 % 60, s % 60), osd)
        }
    }
}

// MARK: - Banner

/** Port of the prototype's vWatch: every string/color the banner shows. */
private class BannerData(info: WatchInfo, model: AppModel, t: Theme, now: Instant, trailerOn: Boolean) {
    class Entry(val time: String, val title: String, val isNow: Boolean)
    private val ch = info.channel
    private val s = info.slot
    private val item = s.item
    private val pos = info.position
    private val paused = model.playback?.paused == true
    private val behind = if (!info.live && now >= s.start && now < s.end) now.secondsSince(s.start) - pos else 0.0
    val number = ch.number
    val name = ch.name
    val tag = ch.tag
    val title = item.displayTitle
    val sub = sub(item)
    /** The progress bar's labels (WatchInfo.bar): the time into the program and when it ends. */
    private val b = info.bar(now)
    val elapsed = b.first
    val ends = b.second
    val timeRange = Clock.range(s.start, s.end)
    val progress = b.third.toFloat()
    /** Midnight Movie's status badge (LIVE / BREAK / START OVER / PAUSED) and its color. */
    val badge = if (paused) "PAUSED" else if (info.live) (if (info.isBreak) "BREAK" else "LIVE") else "START OVER"
    val badgeBg = if (paused) t.dim else if (info.live) (if (info.isBreak) t.breakBadge else t.accent) else t.startOverBadge
    val status = when {
        paused -> "Paused"   // the time into the program is the bar's own label
        info.live -> if (info.isBreak) "${if (trailerOn) "Trailers" else "Station break"} · back at ${Clock.time(s.end)}" else "Live"
        behind >= 60 -> "${Math.round(behind / 60)} min behind live"
        behind >= 3 -> "${Math.round(behind)} s behind live"
        else -> "From the beginning"
    } + (model.sleepText(now)?.let { " · $it" } ?: "")
    val statusColor = if (!paused && info.live && !info.isBreak) t.accent else t.mute
    val nextTitle = info.next?.item?.displayTitle ?: "More after this"
    val nextTime = info.next?.let { "${Clock.time(it.start)} ${Clock.ap(it.start)}" } ?: ""
    val actions = model.watchActions().map { it.label }
    val focus = model.bannerFocus
    /** OK would bring up the buttons, so the status ends " · Press ◉ for options": not over the spot (OK skips it), nor
     *  in a break with a next program (OK is the card's "Watch <next> now"), as `pressWatch` decides. */
    val options = model.bannerFocus < 0 && SpotOnAir.started == null && !(info.isBreak && info.next != null)
    /** The progress bar has the remote's focus (no button does then). */
    val bar = model.barFocused && model.bannerFocus >= 0
    val skipCue = model.skipCue
    /** The open Audio or Subtitles list: the button it's over, its rows, the one on and the one focused. */
    class Menu(val anchor: Int, val rows: List<String>, val on: Int, val focus: Int)
    val menu: Menu? = model.trackMenu?.let { m ->
        val c = model.trackChoices(m.kind)
        if (c.isEmpty()) null else Menu(model.bannerFocus, c.map { it.label }, c.indexOfFirst { it.on }, m.focus.coerceAtMost(c.size - 1))
    }
    /** The lineup strip: this slot plus the next three, "9:30 PM" then "10:00" until the meridiem changes. */
    val tonight: List<Entry> = run {
        var prevAP = ""
        (listOf(s) + model.slots(ch, s.start, s.start.plusSeconds(4 * 3600L)).filter { it.start >= s.end }.take(3)).map { x ->
            val ap = Clock.ap(x.start)
            Entry(Clock.time(x.start) + (if (ap == prevAP) "" else " $ap"), x.item.displayTitle, x.start == s.start).also { prevAP = ap }
        }
    }

    companion object {
        /** "1987 · PG" for a film, "“Pilot” · S1 E1" for an episode. */
        fun sub(item: MediaItem): String = if (item.kind == MediaItem.Kind.movie) listOfNotNull(item.year?.toString(), item.contentRating).joinToString(" · ")
            else listOfNotNull("“${item.title}”", item.seasonEpisode.ifEmpty { null }).joinToString(" · ")
    }
}

/** The height of the banner's row of buttons: the design's 52, or on a phone held sideways a finger's 48 dp. */
private fun buttonRow(phonePoint: Float) = maxOf(52f, 48 * phonePoint)

@Composable
private fun Banner(d: BannerData) {
    val t = LocalTheme.current
    val model = LocalModel.current
    /** The remote's way to run a banner button: focus it, then Select (not the number box's OK). An open track list only
     *  goes away, as with a tap beside it: Select would pick the row a finger had scrolled to. */
    val run = { i: Int ->
        model.closeEntry()
        if (model.trackMenu != null) { model.trackMenu = null; model.bannerLater() }
        else { model.bannerFocus = i; model.barFocused = false; model.press(RemoteCommand.select) }
    }
    // A tap on the banner is not a tap on the picture (Play/Pause). It puts an open track list away, as a tap beside
    // the list does. While the banner shows only the program it is the remote's Select: the buttons, as its hint says
    // (in a break, the card's "Watch <next> now"), never the spot's skip. Between the buttons it does nothing.
    Box(Modifier.backgroundTap {
        if (model.trackMenu != null) { model.trackMenu = null; model.bannerLater() }
        else if (d.focus < 0 && SpotOnAir.started == null) { model.closeEntry(); model.press(RemoteCommand.select) }
    }) {
        if (t.id == ThemeID.MIDNIGHT) Midnight(d, t, run) else Late(d, t, run)
    }
}

/** The row of buttons, with the open track list over its button. On a phone it is as tall as a finger, so it seldom
 *  fits: it slides sideways then, and keeps the focused button in view. The list is the row's there, not its button's:
 *  what slides is cut off at the row's edges, and a list near the right one stays inside it. */
@Composable
private fun Buttons(d: BannerData, spacing: Float, button: @Composable (Int, String) -> Unit) {
    val model = LocalModel.current
    val phone = LocalPhonePoint.current > 0
    val slide = rememberScrollState()
    /** Where each button is in the row, and the row in the window. */
    val places = remember { mutableStateMapOf<Int, Rect>() }
    val row = remember { arrayOfNulls<LayoutCoordinates>(1) }
    if (phone) {
        // A finger sliding the row holds the banner up, as a press does, and is no swipe for the player.
        LaunchedEffect(Unit) { snapshotFlow { slide.value }.collect { model.bannerLater() } }
        DisposableEffect(Unit) {
            onSlidingRow = { p -> slide.maxValue > 0 && row[0]?.takeIf { it.isAttached }?.boundsInRoot()?.contains(p) == true }
            onDispose { onSlidingRow = { false } }
        }
        LaunchedEffect(d.actions, d.focus) {
            withFrameNanos {}   // laid out by then
            val b = places[d.focus] ?: return@LaunchedEffect
            slide.animateScrollTo(slide.value.coerceAtLeast(b.right.toInt() - slide.viewportSize).coerceAtMost(b.left.toInt()), tween(150, easing = EaseOut))
        }
    }
    Box(Modifier.fillMaxWidth().onPlaced { row[0] = it }) {
        Row(if (phone) Modifier.horizontalScroll(slide) else Modifier, Arrangement.spacedBy(spacing.dp), Alignment.CenterVertically) {
            d.actions.forEachIndexed { i, label ->
                Box(Modifier.onPlaced { places[i] = it.boundsInParent() }) {
                    button(i, label)
                    if (!phone) d.menu?.takeIf { it.anchor == i }?.let { TrackList(it, Modifier.above(16.dp)) }
                }
            }
        }
        if (phone) d.menu?.let { m -> TrackList(m, Modifier.above(16.dp) { (places[m.anchor]?.left?.toInt() ?: 0) - slide.value }) }
    }
}

/** No panel: the rows sit on the picture over `BottomScrim`, with a shadow of their own, in four lines (the channel, the
 *  title with its year or episode, the progress, then the strip or the buttons). */
@Composable
private fun Late(d: BannerData, t: Theme, run: (Int) -> Unit) {
    val shadow = textShadow()
    val pt = LocalPhonePoint.current
    // 80 from the sides and 60 from the bottom (the pause bar's rows sit on the title and progress rows).
    Column(Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, bottom = 4.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Txt("${d.number}", t.body(22, FontWeight.Bold).copy(color = t.accentInk),
                Modifier.background(t.accent, RoundedCornerShape(50)).padding(vertical = 2.dp, horizontal = 12.dp))
            Txt(d.name, t.body(24, FontWeight.SemiBold).copy(color = t.ink, shadow = shadow), lines = 1)
            Txt("· ${d.tag}", t.body(24).copy(color = t.mute, shadow = shadow), Modifier.weight(1f), lines = 1)
            // What's next, while the strip doesn't say it: the buttons have its row, or nothing follows tonight.
            if (d.focus >= 0 || d.tonight.size < 2) {
                Txt("Up next · ${d.nextTime}".uppercase(), t.body(20, FontWeight.SemiBold).copy(color = t.dim, letterSpacing = 0.14.em, shadow = shadow),
                    Modifier.padding(start = 52.dp), lines = 1)   // SwiftUI's Spacer(minLength: 40) between two 12 gaps
                Txt(d.nextTitle, t.body(24, FontWeight.SemiBold).copy(color = t.ink, shadow = shadow), lines = 1)
            }
        }
        Row(Modifier.padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(20.dp)) {
            Txt(d.title, t.heading(56, FontWeight.Bold).copy(color = t.ink, letterSpacing = (-0.025).em, shadow = shadow),
                Modifier.alignByBaseline().weight(1f, fill = false), lines = 1)
            Txt(d.sub, t.body(28).copy(color = t.mute, shadow = shadow), Modifier.alignByBaseline(), lines = 1)
        }
        val row = t.body(24, FontWeight.SemiBold).copy(color = t.ink, shadow = shadow)
        Row(Modifier.padding(top = 14.dp), horizontalArrangement = Arrangement.spacedBy(20.dp), verticalAlignment = Alignment.CenterVertically) {
            Txt(d.elapsed, row.copy(fontFeatureSettings = "tnum"))
            Bar(d.progress, 6f, 3f, Color.White.copy(alpha = 0.3f), t.accent, Modifier.weight(1f), d.skipCue, d.bar)
            Txt(d.ends, row)
            StatusText(d.status, d.statusColor, d.options, row.copy(textAlign = TextAlign.End), t.body(22).copy(color = t.dim, shadow = shadow), Modifier.widthIn(min = 300.dp))
        }
        Box(Modifier.padding(top = 18.dp).heightIn(min = buttonRow(pt).dp), contentAlignment = Alignment.CenterStart) {
            if (d.focus >= 0) {
                Buttons(d, maxOf(14f, 8 * pt)) { i, label ->
                    val f = i == d.focus && !d.bar
                    val scale by animateFloatAsState(if (f && pt == 0f) 1.05f else 1f, tween(150, easing = EaseOut), label = "chip")   // a phone's row would cut it off
                    Txt(label, t.body(maxOf(24f, 16 * pt), FontWeight.SemiBold).copy(color = if (f) t.focusInk else t.ink),
                        Modifier.scale(scale).onTouch { run(i) }.background(if (f) t.focusBg else t.panel2, RoundedCornerShape(50))
                            .heightIn(min = (48 * pt).dp).wrapContentHeight().padding(vertical = 10.dp, horizontal = maxOf(24f, 16 * pt).dp))
                }
            } else {
                val measurer = rememberTextMeasurer()
                ShareRow(14.dp, 48.dp, d.tonight.map { measurer.measure(it.title, t.body(24), maxLines = 1).size.width }) {
                    Txt("Tonight on ${d.name}".uppercase(), t.body(20, FontWeight.SemiBold).copy(color = t.dim, letterSpacing = 0.14.em))
                    d.tonight.forEach { x ->
                        Row(Modifier.background(if (x.isNow) t.panel2 else Color.Transparent, RoundedCornerShape(50))
                            .padding(vertical = 8.dp, horizontal = if (x.isNow) 18.dp else 0.dp),
                            horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                            if (x.isNow) Box(Modifier.size(8.dp).background(t.accent, CircleShape))
                            Txt(x.time, t.body(22, FontWeight.SemiBold).copy(color = t.accent))
                            Txt(x.title, t.body(24).copy(color = t.ink), Modifier.weight(1f, fill = false), lines = 1)
                        }
                    }
                }
            }
        }
    }
}

/** SwiftUI's .shadow(color: .black.opacity(0.6), radius: 8, y: 2) on the banner's and the pause bar's text, in stage
 *  points; Skia's blur radius r means sigma 0.57735·r + 0.5. */
@Composable
private fun textShadow() = with(LocalDensity.current) { Shadow(Color.Black.copy(alpha = 0.6f), Offset(0f, 2.dp.toPx()), skiaRadius(8.dp.toPx())) }

/** The fade up from the bottom of the window under the Late Show banner and the pause bar: one for both, so the banner
 *  going away over a pause doesn't darken it twice. 460 of the stage, more with a phone's taller buttons; what the window
 *  has below the stage is as dark as its end. */
@Composable
private fun BottomScrim(alpha: () -> Float) {
    val w = LocalWindowRect.current
    val top = 672 - buttonRow(LocalPhonePoint.current)
    Box(Modifier.at(Rect(w.left, top, w.right, w.bottom)).graphicsLayer { this.alpha = alpha() }
        .background(Brush.verticalGradient(0f to Color.Transparent, 0.4f to Color.Black.copy(alpha = 0.55f), 1f to Color.Black.copy(alpha = 0.8f),
            endY = with(LocalDensity.current) { 460.dp.toPx() })))
}

/** The prototype's bCable block: a channel-number block beside a bevelled info box, everything square and in caps, drawn
 *  at about three quarters of the prototype's size. The number block is as tall as the info box (HStack
 *  .fixedSize(vertical) with maxHeight .infinity). On tvOS both `.background(fill)`s sit inside the safe area (80 pt
 *  sides, 60 pt bottom), so SwiftUI runs them out to the screen's edges: the number block left and down, the info box
 *  right and down (the 72/56 pt banner margins). */
@Composable
private fun Midnight(d: BannerData, t: Theme, run: (Int) -> Unit) {
    val pt = LocalPhonePoint.current
    val side = if (Platform.isTV) 72f else 0f
    val below = if (Platform.isTV) 56f else 0f
    Layout({
        Column(Modifier.bevelled(t.accent, t.numberBevelLight, t.numberBevelDark, bleedStart = side, bleedBottom = below).padding(vertical = 14.dp, horizontal = 12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally) {
            Txt("${d.number}", t.heading(92).copy(color = t.accentInk), Modifier.lineBox(92 * 0.9f))   // CSS line-height: .9
            Txt(t.heading(d.name), t.heading(22).copy(color = t.accentInk, letterSpacing = 0.06.em, textAlign = TextAlign.Center),
                Modifier.lineHeightTrim(22f), lines = 2)
        }
        Column(Modifier.bevelled(t.bg, t.bevelLight, t.bevelDark, bleedEnd = side, bleedBottom = below).padding(vertical = 16.dp, horizontal = 28.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                Txt(t.heading(d.title), t.heading(52).copy(color = t.ink), Modifier.weight(1f).alignByBaseline().lineBox(52f), lines = 1)
                Txt(d.timeRange, t.body(26, FontWeight.Bold).copy(color = t.accent), Modifier.alignByBaseline())
            }
            val row = t.body(24, FontWeight.SemiBold)
            Row(horizontalArrangement = Arrangement.spacedBy(18.dp), verticalAlignment = Alignment.CenterVertically) {
                Para(d.sub, row.copy(color = t.mute), Modifier.weight(1f, fill = false))
                Txt(d.badge, t.heading(20).copy(color = t.accentInk, letterSpacing = 0.1.em),
                    Modifier.background(d.badgeBg).padding(top = 2.dp, bottom = 1.dp, start = 10.dp, end = 10.dp))
                StatusText(d.status, t.dim, d.options, row.copy(color = t.dim), t.body(22, FontWeight.SemiBold).copy(color = t.dim))
            }
            val bar = t.body(22, FontWeight.Bold).copy(color = t.ink)
            Row(horizontalArrangement = Arrangement.spacedBy(20.dp), verticalAlignment = Alignment.CenterVertically) {
                Txt(d.elapsed, bar.copy(fontFeatureSettings = "tnum"))
                Bar(d.progress, 10f, 0f, t.panel2, t.accent, Modifier.weight(1f), cue = d.skipCue, focused = d.bar)
                Txt(d.ends.uppercase(), bar)
            }
            Row(Modifier.heightIn(min = maxOf(44f, 48 * pt).dp), horizontalArrangement = Arrangement.spacedBy(20.dp), verticalAlignment = Alignment.CenterVertically) {
                if (d.focus >= 0) {
                    // The chips take the whole row: five of them at this size leave no room for the Next line.
                    Buttons(d, maxOf(8f, 8 * pt)) { i, label ->
                        val f = i == d.focus && !d.bar
                        Txt(label.uppercase(), t.heading(maxOf(22f, 17 * pt)).copy(color = if (f) t.focusInk else t.ink, letterSpacing = 0.04.em),
                            Modifier.onTouch { run(i) }.background(if (f) t.focusBg else t.panel2)
                                .heightIn(min = (48 * pt).dp).wrapContentHeight().padding(vertical = 6.dp, horizontal = maxOf(14f, 14 * pt).dp), lines = 1)
                    }
                } else if (d.tonight.isEmpty()) {
                    // The prototype's Next line; the "Tonight on" strip says the same and more, so it takes the row when it has entries.
                    val s = buildAnnotatedString {
                        append("Next${if (d.nextTime.isEmpty()) "" else " " + d.nextTime}: ".uppercase())
                        withStyle(SpanStyle(color = t.ink)) { append(d.nextTitle.uppercase()) }
                    }
                    BasicText(s, Modifier.weight(1f), t.heading(24, FontWeight.Bold).copy(color = t.dim, letterSpacing = 0.04.em),
                        overflow = TextOverflow.Ellipsis, maxLines = 1)
                } else {
                    val strip = t.body(22, FontWeight.SemiBold).copy(letterSpacing = 0.04.em)
                    val measurer = rememberTextMeasurer()
                    ShareRow(24.dp, 40.dp, d.tonight.map { measurer.measure(it.title.uppercase(), strip, maxLines = 1).size.width }) {
                        Txt("Tonight on ${d.name}".uppercase(), strip.copy(color = t.dim))
                        d.tonight.forEach { x ->
                            Row(Modifier.background(if (x.isNow) t.panel2 else Color.Transparent)
                                .padding(vertical = 5.dp, horizontal = if (x.isNow) 12.dp else 0.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                Txt(x.time, strip.copy(color = t.accent))
                                Txt(x.title.uppercase(), strip.copy(color = t.ink), Modifier.weight(1f, fill = false), lines = 1)
                            }
                        }
                    }
                }
            }
        }
    }) { (num, info), c ->
        val nw = 200.dp.roundToPx()
        val gap = 6.dp.roundToPx()
        val iw = (c.maxWidth - nw - gap).coerceAtLeast(0)
        val ip = info.measure(Constraints(iw, iw, 0, c.maxHeight))
        val np = num.measure(Constraints(nw, nw, min(ip.height, c.maxHeight), c.maxHeight))
        layout(c.maxWidth, max(ip.height, np.height)) { np.place(0, 0); ip.place(nw + gap, 0) }
    }
}

/** The stand-by card, the station card's sibling, for a program with no picture (`AppModel.standBy`): what is wrong in a
 *  sentence, whether the app is on it, what is on next, and the press that tries again. */
@Composable
private fun StandByCard(card: StandBy, info: WatchInfo, now: Instant) {
    val model = LocalModel.current
    val t = LocalTheme.current
    val window = LocalWindowRect.current
    Box(Modifier.at(window).background(t.bg).stageIn(window), contentAlignment = Alignment.BottomCenter) {
        Column(Modifier.fillMaxSize().offset(y = (52 - buttonRow(LocalPhonePoint.current)).dp)   // as the station card
            .graphicsLayer { if (model.portrait) { scaleX = 1.6f; scaleY = 1.6f } },
            verticalArrangement = Arrangement.spacedBy(20.dp, Alignment.CenterVertically),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Txt("${info.channel.number}", t.heading(220).copy(color = t.accent), Modifier.lineBox(220f))   // CSS line-height: 1
            Txt(t.heading(info.channel.name), t.heading(80).copy(color = t.ink, letterSpacing = t.headingTracking.em), Modifier.lineBox(80f))
            Column(Modifier.padding(top = 16.dp), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
                Para(card.sentence, t.body(36).copy(color = t.ink, textAlign = TextAlign.Center), Modifier.widthIn(max = if (model.portrait) 1150.dp else 1400.dp))
                if (!model.portrait) {   // portrait: the card is drawn small, and Now playing's panel says and does the rest
                    if (model.standByTries) Txt("Trying again by itself.", t.body(36).copy(color = t.mute))
                    // A program behind the clock waits: nothing follows it by the clock.
                    if (info.live && info.next != null && info.next.start > now)
                        Txt("Next: ${info.next.item.displayTitle} at ${Clock.time(info.next.start)}", t.body(36).copy(color = t.mute, textAlign = TextAlign.Center))
                }
            }
            if (!model.portrait) Box(Modifier.padding(top = 24.dp).alpha(if (model.bannerVisible) 0f else 1f)) {   // it would touch the banner, whose first button does this
                KeyHint("playpause.fill", "arrow.clockwise", "Try again") { if (model.bannerVisible) model.watchTap() else model.tryAgain() }
            }
        }
        if (card.detail != null && !model.portrait && !model.bannerVisible && model.playback?.paused != true)   // where the banner and the pause bar go
            Para(card.detail, t.body(22).copy(color = t.dim, textAlign = TextAlign.Center), Modifier.padding(bottom = 60.dp).widthIn(max = 1400.dp), maxLines = 2)
    }
}

/** The house spot is an ad (Play's ads policy, App Store 2.5.18): an "Ad" label top left (below a Paused chip), and a
 *  Skip chip bottom right (above the banner or the pause bar) counting down 5 s, then naming the press that skips it; on touch the chip is the button. */
@Composable
private fun SpotChips(started: Instant, now: Instant) {
    val model = LocalModel.current
    val t = LocalTheme.current
    val mm = t.id == ThemeID.MIDNIGHT
    val chip = Modifier.background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(t.radius.dp)).padding(vertical = 18.dp, horizontal = 28.dp)
    val text = t.body(32, FontWeight.SemiBold).copy(color = Color.White)
    Row(Modifier.padding(start = 80.dp, top = if (model.playback?.paused == true) 160.dp else 72.dp).then(chip),
        horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
        Txt("Ad".uppercase(), (if (mm) t.heading(24) else t.body(24, FontWeight.Bold)).copy(color = t.accentInk, letterSpacing = 0.1.em),
            Modifier.background(t.accent, RoundedCornerShape(if (mm) 0.dp else 8.dp)).padding(top = 3.dp, bottom = 2.dp, start = 12.dp, end = 12.dp))
        Txt("Message from Soyboi", text)
    }
    val skippable = SpotOnAir.skippable
    val left = ceil(AppModel.spotSkipDelay - now.secondsSince(started)).toInt().coerceIn(1, AppModel.spotSkipDelay.toInt())
    val s = buildAnnotatedString {
        if (!skippable) append("Skip in $left")
        else if (Platform.isTV) { append("Press "); appendInlineContent("ok", "◉"); append(" to skip  ›") }
        else append("Skip  ›")
    }
    Box(Modifier.fillMaxSize().padding(end = 72.dp, bottom = if (model.bannerVisible || model.playback?.paused == true) (248 + buttonRow(LocalPhonePoint.current)).dp else 64.dp), contentAlignment = Alignment.BottomEnd) {
        BasicText(s, Modifier.onTouch { model.skipSpot() }.then(chip), text.copy(color = Color.White.copy(alpha = if (skippable) 1f else 0.72f)),
            inlineContent = okGlyph(Color.White))
    }
}

/** The Google TV remote's OK (the Siri Remote's button.programmable), inline as "ok". */
private fun okGlyph(color: Color) = mapOf("ok" to InlineTextContent(Placeholder(1.em, 1.em, PlaceholderVerticalAlign.TextCenter)) {
    Canvas(Modifier.fillMaxSize()) {
        val r = size.minDimension / 2
        drawCircle(color, r * 0.9f, style = Stroke(r * 0.2f))   // proportions of the tvOS button.programmable glyph
        drawCircle(color, r * 0.72f)
    }
})

/** Status line plus " · Press ◉ for options" while OK would bring up the banner's buttons (`BannerData.options`); the
 *  remote glyph is TV only. */
@Composable
private fun StatusText(status: String, statusColor: Color, options: Boolean, style: TextStyle, hint: TextStyle, modifier: Modifier = Modifier) {
    val s = buildAnnotatedString {
        withStyle(SpanStyle(color = statusColor)) { append(status) }
        if (options) withStyle(hint.toSpanStyle()) {
            if (Platform.isTV) { append(" · Press "); appendInlineContent("ok", "◉"); append(" for options") }
            else append(" · ${Platform.verb} for options")
        }
    }
    BasicText(s, modifier, style, inlineContent = okGlyph(hint.color))
}

/** Laid out with its bottom `gap` above the top of the box it's in and its left edge `left` px in, or as far as it fits
 *  there; takes no room. */
private fun Modifier.above(gap: Dp, left: () -> Int = { 0 }) = layout { measurable, c ->
    val p = measurable.measure(Constraints())
    layout(0, 0) { p.place(left().coerceIn(0, max(0, c.maxWidth - p.width)), -p.height - gap.roundToPx()) }
}

/** The banner's Audio or Subtitles list: a check by the choice that's on, the remote's focus, seven rows at most, or five
 *  of a finger's height on a phone (the list slides to keep the focus on the middle row, with a scroll bar when rows are
 *  out of view). A tap plays a row, as the remote's OK does. */
@Composable
private fun TrackList(m: BannerData.Menu, modifier: Modifier) {
    val t = LocalTheme.current
    val model = LocalModel.current
    val pt = LocalPhonePoint.current
    val rowH = maxOf(64f, 48 * pt); val rowW = maxOf(560f, 300 * pt); val n = m.rows.size
    val h = minOf(n, if (pt > 0) 5 else 7) * rowH; val travel = n * rowH - h   // an odd count, so the middle row is whole and so are the rows around it
    val ty by animateFloatAsState(maxOf(0f, minOf(travel, m.focus * rowH - (h - rowH) / 2)), tween(220, easing = EaseInOut), label = "trackList")
    val square = t.radius == 0f
    val panel = RoundedCornerShape(if (square) 0.dp else 24.dp)
    Box(modifier.shadow(30.dp, panel).background(t.panel, panel).padding(10.dp)) {
        Box(Modifier.size(rowW.dp, h.dp).clipToBounds()) {   // rows out of view take no taps
            Column(Modifier.wrapContentHeight(Alignment.Top, unbounded = true).graphicsLayer { translationY = -ty.dp.toPx() }) {
                m.rows.forEachIndexed { i, label ->
                    val f = i == m.focus
                    val ink = if (f) t.focusInk else t.ink
                    Row(Modifier.size(rowW.dp, rowH.dp).background(if (f) t.focusBg else Color.Transparent, RoundedCornerShape(if (square) 0.dp else 14.dp))
                            .onTouch { model.trackMenu = model.trackMenu?.copy(focus = i); model.press(RemoteCommand.select) }.padding(horizontal = 22.dp),
                        horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                        Checkmark(ink, Modifier.size(maxOf(23f, 14 * pt).dp, maxOf(21f, 13 * pt).dp).alpha(if (i == m.on) 1f else 0f))
                        Txt(label, t.body(maxOf(28f, 16 * pt), FontWeight.SemiBold).copy(color = ink), lines = 1)
                    }
                }
            }
        }
        if (travel > 0) {   // the scroll bar, in the right padding
            val thumb = h * h / (n * rowH)
            Box(Modifier.align(Alignment.TopEnd).graphicsLayer { translationX = 7.dp.toPx(); translationY = ((h - thumb) * ty / travel).dp.toPx() }
                .size(4.dp, thumb.dp).background(t.mute, CircleShape))
        }
    }
}

/** Paused with the banner down: the program and the banner's progress bar, over `BottomScrim`. Its two rows are where
 *  the Late Show banner's title and progress rows are (60 from the bottom, plus the strip's row and the 18 above it), so
 *  the banner going away leaves the title in place; the bar runs on where the banner's status was. */
@Composable
private fun PauseBar(info: WatchInfo, now: Instant) {
    val t = LocalTheme.current
    val (elapsed, ends, progress) = info.bar(now)
    val item = info.slot.item
    val mm = t.id == ThemeID.MIDNIGHT
    val shadow = textShadow()
    val model = LocalModel.current
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomStart) {
        // A tap on the bar is not a tap on the picture (Play): it brings the banner's buttons and Back, the pause held.
        // In a paused break and on the stand-by card the bar takes no taps: the card's pills and the spot's Skip chip under
        // it keep theirs, and a tap anywhere else is the picture's.
        Column(Modifier.fillMaxWidth()
            .then(if (info.isBreak || model.standBy != null) Modifier else Modifier.backgroundTap { model.closeEntry(); model.press(RemoteCommand.select) })
            .padding(start = 80.dp, end = 80.dp, top = 160.dp, bottom = (60 + buttonRow(LocalPhonePoint.current) + 18).dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                Txt(t.heading(item.displayTitle), t.heading(56, FontWeight.Bold).copy(color = Color.White, shadow = shadow,
                    letterSpacing = if (mm) 0.em else (-0.025).em),   // as the Late banner's
                    Modifier.alignByBaseline().weight(1f, fill = false), lines = 1)
                Txt(BannerData.sub(item), t.body(28).copy(color = Color.White.copy(alpha = 0.78f), shadow = shadow), Modifier.alignByBaseline(), lines = 1)
            }
            val row = t.body(24, FontWeight.SemiBold).copy(color = Color.White, shadow = shadow)
            Row(horizontalArrangement = Arrangement.spacedBy(20.dp), verticalAlignment = Alignment.CenterVertically) {
                Txt(elapsed, row.copy(fontFeatureSettings = "tnum"))
                Bar(progress.toFloat(), if (mm) 10f else 6f, if (mm) 0f else 3f, Color.White.copy(alpha = 0.3f), t.accent, Modifier.weight(1f))
                Txt(t.heading(ends), row)
            }
        }
    }
}

/** The progress bar, with a ⏪ / ⏩ tag over the playhead while `cue` is −1 / +1 (a skip back or ahead), and a 24-pt knob
 *  on the playhead while it has the remote's focus. */
@Composable
private fun Bar(progress: Float, height: Float, radius: Float, track: Color, fill: Color, modifier: Modifier = Modifier, cue: Int = 0, focused: Boolean = false) {
    val shape = RoundedCornerShape(radius.dp)
    val ink = LocalTheme.current.accentInk
    val knob = LocalTheme.current.ink
    val dir = remember { intArrayOf(1) }.also { if (cue != 0) it[0] = cue }   // the last direction, for the fade-out
    val alpha by animateFloatAsState(if (cue != 0) 1f else 0f, tween(200, easing = EaseOut), label = "skipCue")
    Box(modifier.fillMaxWidth().height(height.dp).background(track, shape).drawWithContent {
        drawContent()
        if (focused) {   // over a soft shadow
            val k = 24.dp.toPx(); val pad = 3.dp.toPx(); val cx = size.width * progress; val cy = size.height / 2
            val r = if (radius > 0) k / 2 else 0f
            drawRoundRect(Color.Black.copy(alpha = 0.3f), Offset(cx - k / 2 - pad, cy - k / 2 - pad + 2.dp.toPx()), Size(k + 2 * pad, k + 2 * pad),
                CornerRadius(if (radius > 0) r + pad else 0f))
            drawRoundRect(knob, Offset(cx - k / 2, cy - k / 2), Size(k, k), CornerRadius(r))
        }
        if (alpha == 0f) return@drawWithContent
        // SwiftUI's backward.fill / forward.fill at 22 pt bold on a 60 × 36 tag, its center 24 above the bar's top.
        val w = 60.dp.toPx(); val h = 36.dp.toPx()
        val cx = (size.width * progress).coerceIn(w / 2, size.width - w / 2); val cy = -24.dp.toPx()
        val r = if (radius > 0) h / 2 else 0f
        drawRoundRect(fill, Offset(cx - w / 2, cy - h / 2), Size(w, h), CornerRadius(r), alpha = alpha)
        val gw = 15.dp.toPx(); val gh = 9.dp.toPx(); val s = dir[0].toFloat()
        val glyph = Path().apply {
            for (k in listOf(-1f, 0f)) {   // two triangles pointing the skip's way
                val base = cx + s * k * gw
                moveTo(base, cy - gh); lineTo(base + s * gw, cy); lineTo(base, cy + gh); close()
            }
        }
        drawPath(glyph, ink, alpha = alpha)
    }) {
        Box(Modifier.fillMaxWidth(progress).fillMaxHeight().background(fill, shape))
    }
}

/** SwiftUI's HStack for the "Tonight on" strip, as the Apple apps lay it out: the first of [stripTries] that fits,
 *  counting each whole entry at its full width and each cut one at its width without its title (`flex`: the titles'
 *  widths) plus `minTitle`. The first child (the fixedSize kicker) keeps its full width. Then each entry takes all it
 *  wants of what is left once the ones after it keep their width without their title, and those after the first cut
 *  one `minTitle` too. So a full row is cut from its end, never ends on a sliver of a title or a time alone, names the
 *  next program while it can, and squeezes no time (Txt would wrap it). One pass, placed from the leading edge. */
@Composable
private fun ShareRow(spacing: Dp, minTitle: Dp, flex: List<Int>, content: @Composable () -> Unit) {
    Layout(content) { ms, c ->
        if (ms.isEmpty()) return@Layout layout(c.minWidth, c.minHeight) {}
        val gap = spacing.roundToPx()
        val least = minTitle.roundToPx()
        val es = ms.drop(1)
        val want = es.map { it.maxIntrinsicWidth(c.maxHeight) }
        val bare = want.mapIndexed { i, w -> w - flex.getOrElse(i) { 0 } }
        val kicker = ms[0].measure(Constraints(maxHeight = c.maxHeight))
        val room = if (c.hasBoundedWidth) c.maxWidth - kicker.width else Constraints.Infinity
        val (shown, whole) = stripTries(es.size).firstOrNull { (k, w) ->
            (0 until k).sumOf { i -> gap + if (i < w) want[i] else bare[i] + least } <= room
        } ?: (0 to 0)
        var left = room - gap * shown
        val ps = listOf(kicker) + (0 until shown).map { i ->
            val w = min(want[i], left - (i + 1 until shown).sumOf { j -> bare[j] + if (j > whole) least else 0 })
            left -= w
            es[i].measure(Constraints(maxWidth = w, maxHeight = c.maxHeight))
        }
        val h = ps.maxOf { it.height }.coerceIn(c.minHeight, c.maxHeight)
        layout((ps.sumOf { it.width } + gap * (ps.size - 1)).coerceIn(c.minWidth, c.maxWidth), h) {
            var x = 0
            ps.forEach { it.placeRelative(x, (h - it.height) / 2); x += it.width + gap }
        }
    }
}

/** The strips the "Tonight on" row tries, best first, as (entries shown, how many of them whole), as the Apple apps'
 *  StripTry.all: all the entries, then one fewer, down to none, each with its last entry whole and then cut. Before the
 *  program on now alone come the first two both cut, so the next program is named while it can be. */
private fun stripTries(n: Int): List<Pair<Int, Int>> =
    (n downTo 1).flatMap { k -> listOf(k to k, k to k - 1) + if (k == 2) listOf(2 to 0) else emptyList() } + (0 to 0)

@Composable
private fun Txt(text: String, style: TextStyle, modifier: Modifier = Modifier, lines: Int = Int.MAX_VALUE) =
    BasicText(text, modifier, style, overflow = if (lines < Int.MAX_VALUE) TextOverflow.Ellipsis else TextOverflow.Clip, maxLines = lines)

/** `.frame(height: h)` on one line of display type: an `h`-tall box with the text centred in it, overflowing unclipped. */
private fun Modifier.lineBox(h: Float) = height(h.dp).wrapContentHeight(Alignment.CenterVertically, unbounded = true)

/** Midnight Movie's one-off colors (the prototype's bCable block); Late Show never reads them. */
private val Theme.startOverBadge get() = hex("#7fd39a")
private val Theme.numberBevelLight get() = hex("#ff9a8f")
private val Theme.numberBevelDark get() = hex("#a8231a")

/** CSS `border: 6px solid` with mitred light top/left and dark bottom/right edges around a solid fill. The fill (only)
 *  runs `bleed…` points past the box, SwiftUI's background extending into the safe area. */
private fun Modifier.bevelled(fill: Color, light: Color, dark: Color, bleedStart: Float = 0f, bleedEnd: Float = 0f, bleedBottom: Float = 0f) = drawBehind {
    val w = size.width
    val h = size.height
    val b = 6.dp.toPx()
    drawRect(fill, Offset(-bleedStart.dp.toPx(), 0f), Size(w + (bleedStart + bleedEnd).dp.toPx(), h + bleedBottom.dp.toPx()))
    drawPath(Path().apply { moveTo(0f, 0f); lineTo(w, 0f); lineTo(w - b, b); lineTo(b, b); lineTo(b, h - b); lineTo(0f, h); close() }, light)
    drawPath(Path().apply { moveTo(w, h); lineTo(0f, h); lineTo(b, h - b); lineTo(w - b, h - b); lineTo(w - b, b); lineTo(w, 0f); close() }, dark)
}.padding(6.dp)

