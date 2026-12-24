package com.rerunguide.core

import java.time.Instant
import kotlin.math.min
import kotlin.math.pow

/**
 * A program whose stream is lost (it ended long before the program does, failed once it had started, or stands still) is
 * loaded again at the clock's position. How long a stand is one, and how often: `limit` times, and as often again once
 * it has played well for a while, so a file that really is shorter than its listed runtime is not loaded forever.
 * Also what a stream that fails gets next (`failed`), and how long the stand-by card waits to try by itself (`cardWait`).
 */
class StreamRetries {
    var used = 0
        private set
    private var stood = 0
    private var played = 0
    private var waits = 0

    /** Another second of a program that is meant to play: `waiting` for its stream or playing, or `ended` with so many
     *  seconds of the program left. True: load it again, one try spent. */
    fun tick(waiting: Boolean, ended: Double? = null): Boolean {
        if (ended != null) return ended > early && take()
        if (waiting) { stood += 1; return stood >= stall && take() }
        stood = 0; played += 1
        if (played >= settled) { used = 0; waits = 0 }
        return false
    }

    /** The stream failed. True: load it again, one try spent. */
    fun take(): Boolean {
        if (used >= limit) return false
        used += 1; stood = 0; played = 0
        return true
    }

    /** What a program's failed stream gets: one of the tries above, its quiet second try, a load without its subtitle, or
     *  the stand-by card. */
    enum class Answer { again, second, withoutSubtitle, card }

    /** The stream, or the request for it, failed. Once the picture had `started` it is loaded again while there are tries,
     *  and so is such a retry that shows none, unless the server is not there at all (`offline`). Before the first picture
     *  an error gets a second try with the same subtitle, once per program tuned (`tried`: it has had it); a stream that
     *  was only too `late` gets none. Then its `subtitle` is to blame, if it has one. */
    fun failed(started: Boolean, offline: Boolean, late: Boolean, tried: Boolean, subtitle: Boolean): Answer {
        if ((started || (used > 0 && !offline)) && take()) return Answer.again
        if (started || offline) return Answer.card
        if (used == 0 && !late && !tried) return Answer.second
        return if (subtitle) Answer.withoutSubtitle else Answer.card
    }

    /** Under the card for a stream that failed: seconds until the program is loaded again by itself, twice as long each
     *  time, five minutes at most. */
    fun cardWait(): Double {
        waits += 1
        return min(300.0, 30 * 2.0.pow(waits - 1))
    }

    companion object {
        const val limit = 3
        /** Seconds a stream may stand still, once its first frame has shown. */
        const val stall = 20
        /** A stream that ends with at most this much of the program left has simply ended. */
        const val early = 30.0
        /** Seconds of playing, since the last retry, that earn the tries back. */
        const val settled = 120
        /** A program asked for with a subtitle that shows no picture within this many seconds is loaded without it. A server
         *  that burns the subtitle in needs time to start. */
        const val subtitleStart = 35.0
        /** Under the stand-by card, a server that gave no answer is asked again this often. */
        const val lookAgain = 30.0
    }
}

/**
 * The clock of a program started over: `offset` seconds into it at `since`, and on from there with the time of day. It
 * stands while the program is `paused`, and while its picture doesn't run (`runs`: a stream still to come, a stall, the
 * stand-by card), so an outage costs the viewer nothing. With at most `StreamRetries.early` left it runs on without a
 * picture: a file a little shorter than listed has none there, and the break must come. `end`: where in it the program
 * is over.
 * shortcut: a file much shorter than listed whose server fails past its end holds the program at the stand-by card until
 * the viewer moves on, let it run on from there if one is ever met.
 */
data class ProgramClock(val offset: Double, val since: Instant, val paused: Boolean, val runs: Boolean, val end: Double) {
    val stands: Boolean get() = paused || (!runs && end - offset > StreamRetries.early)
    fun place(at: Instant): Double = offset + (if (stands) 0.0 else at.secondsSince(since))

    /** The picture runs from `at` on, or doesn't: the place so far is kept. Not while paused: `since` says how fresh the
     *  stream is then. */
    fun turn(on: Boolean, at: Instant): ProgramClock = if (paused) copy(runs = on) else copy(offset = place(at), since = at, runs = on)
}
