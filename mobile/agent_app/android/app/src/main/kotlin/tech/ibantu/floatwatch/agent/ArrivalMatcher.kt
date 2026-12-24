package tech.ibantu.floatwatch.agent

/**
 * Decides which recorded SMS arrivals have their message in the inbox.
 *
 * A pure function on numbers: arrival times, inbox ids and inbox times. No
 * Android, no storage, no logging, so it can be tested on the computer.
 *
 * Each arrival is matched to at most one inbox message whose time is within
 * [WINDOW_MS] of it, and each inbox message serves at most one arrival. An
 * unmatched arrival is still pending while it is at most [GRACE_MS] old (the
 * Messages app may still be saving it); older than that, its message was
 * deleted before FloatWatch could read it.
 */
object ArrivalMatcher {

    /** An arrival and an inbox message match when their times differ by at most this. */
    const val WINDOW_MS = 60_000L

    /** An unmatched arrival older than this counts as deleted before reading. */
    const val GRACE_MS = 120_000L

    /** One inbox message: its id and its time. Never its text. */
    data class InboxDate(val inboxId: Long, val dateMillis: Long)

    /** An arrival and the inbox message it was matched to. */
    data class Match(val arrivalMillis: Long, val inbox: InboxDate)

    /**
     * [matched] in arrival order; [pending] and [deleted] are arrival times,
     * oldest first. Every arrival given is in exactly one of the three.
     */
    data class Result(
        val matched: List<Match>,
        val pending: List<Long>,
        val deleted: List<Long>,
    )

    /**
     * Matches [arrivals] (times in milliseconds) to [inbox] messages at time
     * [now]. Inbox messages in [alreadyMatched] were used by earlier checks
     * and are never used again. A message is its id and its time together:
     * Android can give a new message the id of a deleted one, and that new
     * message, with its new time, is free to match.
     *
     * Matching goes in time order: the oldest arrival takes the earliest free
     * inbox message within [WINDOW_MS] of it, then the next arrival, and so
     * on. With the same window for every arrival, this matches as many as any
     * pairing can, so the fewest arrivals are flagged by mistake. Input order
     * does not matter. Never throws.
     */
    fun match(
        arrivals: List<Long>,
        inbox: List<InboxDate>,
        alreadyMatched: Set<InboxDate>,
        now: Long,
    ): Result {
        val sortedArrivals = arrivals.sorted()
        val candidates = inbox
            .distinct()
            .filter { it !in alreadyMatched }
            .sortedWith(compareBy<InboxDate>({ it.dateMillis }, { it.inboxId }))
        val used = BooleanArray(candidates.size)

        val matched = ArrayList<Match>()
        val pending = ArrayList<Long>()
        val deleted = ArrayList<Long>()

        // Inbox messages before this index are too early for the current
        // arrival, and so for every later one too.
        var start = 0
        for (arrival in sortedArrivals) {
            while (start < candidates.size &&
                candidates[start].dateMillis < arrival - WINDOW_MS
            ) {
                start++
            }

            var taken = -1
            var i = start
            while (i < candidates.size && candidates[i].dateMillis <= arrival + WINDOW_MS) {
                if (!used[i]) {
                    taken = i
                    break
                }
                i++
            }

            when {
                taken >= 0 -> {
                    used[taken] = true
                    matched.add(Match(arrival, candidates[taken]))
                }
                // A negative age (an arrival "in the future" after the clock
                // moved back) stays pending until the clock catches up.
                now - arrival > GRACE_MS -> deleted.add(arrival)
                else -> pending.add(arrival)
            }
        }
        return Result(matched, pending, deleted)
    }
}
