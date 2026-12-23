package com.rerunguide.core

import java.time.Instant

/**
 * A trailer break's trailers: its candidates in order, one after another until the program is back, then the ones that
 * played over again. A row of tries that show nothing starts no new film after `budget` seconds and no replay after
 * twice that, so a server whose trailers all fail gives the station card the rest of the break.
 *
 * `tried`: the films tried, the latest last. `played`: the ones whose trailer played to its end, the longest ago first.
 */
data class TrailerTries(val tried: List<String> = emptyList(), val since: Instant? = null, val played: List<String> = emptyList()) {
    /** The first of `candidates` not tried yet. Once each was, or the budget is spent, the one that played longest ago;
     *  null when none did, or when those fail too. */
    fun next(candidates: List<MediaItem>, now: Instant = Instant.now()): MediaItem? {
        val row = since?.let { now.secondsSince(it) } ?: 0.0
        if (row < budget) candidates.firstOrNull { it.id !in tried }?.let { return it }
        if (row >= 2 * budget) return null
        return played.firstNotNullOfOrNull { id -> candidates.firstOrNull { it.id == id } }
    }

    /** These tries with `item` tried at `now` (the first one starts the clock). */
    fun adding(item: MediaItem, now: Instant = Instant.now()) = TrailerTries(tried - item.id + item.id, since ?: now, played - item.id)

    /** These tries once the last one's trailer has played to its end: the next film's turn, on a new clock. */
    fun finished() = copy(since = null, played = played + listOfNotNull(tried.lastOrNull()))

    /** These tries with the clock stopped, for a trailer that had started before it failed: the time it played was no
     *  failed attempt, so the next try starts the clock again.
     *  ponytail: the stall before that failure isn't counted either; still bounded, by the candidates. */
    fun restarted() = copy(since = null)

    companion object {
        /** A trailer that shows no first frame within this many seconds is given up for the next one. */
        const val startTimeout = 10.0
        /** No untried film starts this many seconds after the first try, and no replay after twice as many.
         *  ponytail: a try started just inside it still gets its whole timeout (some 60 s in all at worst, for a server
         *  that stops answering); clamp the timeouts to what is left of the budget if that shows. */
        const val budget = 20.0

        /** The films a break can trail, at most `limit` of them: about as many as fill the longest break (33 minutes).
         *  First the channel's `own`, then the `library`'s: of those only the ones with a rating that `own` has, so six
         *  family films don't bring in an R one, unless there is no `own` or the library's are `safe` as they are. Each
         *  list from a spot `seed` picks and spread over it, the first four a quarter apart, the next ones between:
         *  neighbours are often one series, or share a library section and its lack of trailers.
         *  shortcut: an own film without a rating lets in every library film without one, and an own rating that no other
         *  film has leaves the channel its own trailers alone; rank the ratings if either shows. */
        fun candidates(own: List<MediaItem>, safe: Boolean, seed: ULong, limit: Int = 16, library: () -> List<MediaItem>): List<MediaItem> {
            val out = LinkedHashMap<String, MediaItem>()   // by id: the holiday channel can air a film twice a day
            fun take(pool: List<MediaItem>) {
                if (pool.isEmpty()) return
                val start = (seed % pool.size.toULong()).toInt()
                val step = maxOf(1, pool.size / 4)
                val then = maxOf(1, pool.size / 16)
                for (k in 0 until 4 * pool.size) {
                    if (out.size >= limit) return
                    val m = pool[(start + k % 4 * step + k / 4 * then) % pool.size]
                    out.putIfAbsent(m.id, m)
                }
            }
            take(own)
            if (out.size < limit) {
                val aired = own.map { it.contentRating }.toSet()
                take(if (own.isEmpty() || safe) library() else library().filter { it.contentRating in aired })
            }
            return out.values.toList()
        }
    }
}
