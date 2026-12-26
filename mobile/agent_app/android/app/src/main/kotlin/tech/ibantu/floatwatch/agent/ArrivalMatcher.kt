package tech.ibantu.floatwatch.agent

/**
 * Decides, for each recorded SMS arrival, whether FloatWatch has read its
 * message.
 *
 * A pure function on numbers: arrival times, inbox ids and inbox times. No
 * Android, no storage, no logging, so it can be tested on the computer.
 *
 * An inbox message is its id and its time together: Android can give a new
 * message the id of a deleted one, and with its new time it is a different
 * message.
 *
 * Each arrival ends in exactly one of four lists:
 * - matched: a message capture has read and saved ("captured") is within
 *   [WINDOW_MS] of it. Each captured message closes at most one arrival.
 * - waiting: no captured message, but a message still in the inbox that
 *   capture has not reached yet is within [WINDOW_MS]. Capture will read it,
 *   so the arrival waits, however old it is.
 * - pending: neither, and at most [GRACE_MS] old (the Messages app may still
 *   be saving it).
 * - deleted: neither, and older than that: the message was deleted before
 *   FloatWatch could read it.
 */
object ArrivalMatcher {

    /** An arrival and an inbox message match when their times differ by at most this. */
    const val WINDOW_MS = 60_000L

    /** An arrival with no message found, older than this, counts as deleted before reading. */
    const val GRACE_MS = 120_000L

    /** One inbox message: its id and its time. Never its text. */
    data class InboxDate(val inboxId: Long, val dateMillis: Long)

    /** An arrival and the captured message that closed it. */
    data class Match(val arrivalMillis: Long, val captured: InboxDate)

    /**
     * [matched] in arrival order; [waiting], [pending] and [deleted] are
     * arrival times, oldest first. Every arrival given is in exactly one.
     */
    data class Result(
        val matched: List<Match>,
        val waiting: List<Long>,
        val pending: List<Long>,
        val deleted: List<Long>,
    )

    /**
     * Judges [arrivals] (times in milliseconds) at time [now] against the
     * [captured] messages and the inbox messages [notYetCaptured].
     *
     * Matching goes in time order: the oldest arrival takes the earliest free
     * message within [WINDOW_MS] of it, then the next arrival, and so on.
     * With the same window for every arrival, this pairs as many as any
     * pairing can. Captured messages are tried first; only the arrivals left
     * then try the messages not yet captured. Input order and repeated
     * messages do not matter. Never throws.
     */
    fun match(
        arrivals: List<Long>,
        captured: List<InboxDate>,
        notYetCaptured: List<InboxDate>,
        now: Long,
    ): Result {
        val capturedRows = captured.distinct()
        val capturedSet = capturedRows.toSet()
        val uncapturedRows = notYetCaptured.distinct().filter { it !in capturedSet }

        val sortedArrivals = arrivals.sorted()
        val closing = pairInTimeOrder(sortedArrivals, capturedRows)

        val matched = ArrayList<Match>()
        val left = ArrayList<Long>()
        for ((i, arrival) in sortedArrivals.withIndex()) {
            val row = closing[i]
            if (row != null) matched.add(Match(arrival, row)) else left.add(arrival)
        }

        val holding = pairInTimeOrder(left, uncapturedRows)
        val waiting = ArrayList<Long>()
        val pending = ArrayList<Long>()
        val deleted = ArrayList<Long>()
        for ((i, arrival) in left.withIndex()) {
            when {
                holding[i] != null -> waiting.add(arrival)
                // A negative age (an arrival "in the future" after the clock
                // moved back) stays pending until the clock catches up.
                now - arrival > GRACE_MS -> deleted.add(arrival)
                else -> pending.add(arrival)
            }
        }
        return Result(matched, waiting, pending, deleted)
    }

    /**
     * Pairs [sortedArrivals] with [rows] in time order, each row used at most
     * once. The answer lines up with [sortedArrivals]: at each index, the row
     * that arrival got, or null. Kept by index, so two arrivals in the same
     * millisecond stay apart.
     */
    private fun pairInTimeOrder(sortedArrivals: List<Long>, rows: List<InboxDate>): List<InboxDate?> {
        val candidates = rows.sortedWith(compareBy<InboxDate>({ it.dateMillis }, { it.inboxId }))
        val used = BooleanArray(candidates.size)
        val pairing = ArrayList<InboxDate?>(sortedArrivals.size)

        // Rows before this index are too early for the current arrival, and
        // so for every later one too.
        var start = 0
        for (arrival in sortedArrivals) {
            while (start < candidates.size &&
                candidates[start].dateMillis < arrival - WINDOW_MS
            ) {
                start++
            }
            var taken: InboxDate? = null
            var i = start
            while (i < candidates.size && candidates[i].dateMillis <= arrival + WINDOW_MS) {
                if (!used[i]) {
                    used[i] = true
                    taken = candidates[i]
                    break
                }
                i++
            }
            pairing.add(taken)
        }
        return pairing
    }
}
