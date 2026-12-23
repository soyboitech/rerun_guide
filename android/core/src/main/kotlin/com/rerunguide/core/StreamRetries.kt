package com.rerunguide.core

/**
 * A program whose stream is lost (it ended long before the program does, failed once it had started, or stands still) is
 * loaded again at the clock's position. How long a stand is one, and how often: `limit` times, and as often again once
 * it has played well for a while, so a file that really is shorter than its listed runtime is not loaded forever.
 */
class StreamRetries {
    var used = 0
        private set
    private var stood = 0
    private var played = 0

    /** Another second of a program that is meant to play: `waiting` for its stream or playing, or `ended` with so many
     *  seconds of the program left. True: load it again, one try spent. */
    fun tick(waiting: Boolean, ended: Double? = null): Boolean {
        if (ended != null) return ended > early && take()
        if (waiting) { stood += 1; return stood >= stall && take() }
        stood = 0; played += 1
        if (played >= settled) used = 0
        return false
    }

    /** The stream failed. True: load it again, one try spent. */
    fun take(): Boolean {
        if (used >= limit) return false
        used += 1; stood = 0; played = 0
        return true
    }

    companion object {
        const val limit = 3
        /** Seconds a stream may stand still, once its first frame has shown. */
        const val stall = 20
        /** A stream that ends with at most this much of the program left has simply ended. */
        const val early = 30.0
        /** Seconds of playing, since the last retry, that earn the tries back. */
        const val settled = 120
        /** Under an error card, a server that gave no answer is asked again this often. */
        const val lookAgain = 30.0
    }
}
