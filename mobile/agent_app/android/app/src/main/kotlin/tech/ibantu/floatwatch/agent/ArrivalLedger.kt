package tech.ibantu.floatwatch.agent

/**
 * The bookkeeping of the deleted-message check: recording arrivals, taking
 * the snapshot a check starts from, and applying its verdicts.
 *
 * Pure functions on numbers. No Android, no storage, no logging, so every
 * case can be tested on the computer. [CaptureStore] reads the stored values,
 * calls these under its lock and writes back what they return.
 *
 * A check works in three steps: a [Snapshot] (the last arrival id handed out
 * and the time), the inbox read, then [judge]. Only arrivals recorded before
 * the snapshot are judged, and their age is taken at the snapshot's time. An
 * arrival recorded during the read, a clock that moves either way, or a long
 * pause before judging can therefore never make an arrival look older than it
 * was when the inbox was read. Such arrivals wait for the next check.
 */
object ArrivalLedger {

    /** At most this many arrivals wait to be judged; beyond it the oldest are dropped. */
    const val MAX_ARRIVALS = 500

    /**
     * One recorded SMS arrival: an id (one more than the last handed out)
     * and the time. Never anything from the message. Entries stored before
     * ids existed have id 0.
     */
    data class Arrival(val id: Long, val timeMillis: Long)

    /**
     * The capture position's two marks, kept separately: the largest inbox
     * id and the latest inbox time processed. A row passing either has not
     * been reached by capture.
     */
    data class Mark(val inboxId: Long, val dateMillis: Long)

    /** After [record]: the arrivals, the next id to hand out, and how many were dropped. */
    data class Recorded(val arrivals: List<Arrival>, val nextId: Long, val dropped: Int)

    /**
     * Where a check starts: arrivals with an id up to [lastId] are judged, as
     * at [nowMillis]. [oldestMillis] is the oldest arrival's time, or null
     * when none waits; the inbox is read from shortly before it.
     */
    data class Snapshot(val lastId: Long, val nowMillis: Long, val oldestMillis: Long?)

    /**
     * After [judge]: the arrivals still waiting, the proof left, the verdicts
     * for the arrivals judged, and how many arrivals were left for the next
     * check: recorded after the snapshot, or every arrival while a capture
     * run was in progress.
     */
    data class Judged(
        val arrivals: List<Arrival>,
        val captured: List<ArrivalMatcher.InboxDate>,
        val result: ArrivalMatcher.Result,
        val deferred: Int,
    )

    private val ORDER = compareBy<Arrival>({ it.timeMillis }, { it.id })

    /**
     * Adds an arrival at [timeMillis] with id [nextId]. The list is kept in
     * time order (then id) and holds at most [MAX_ARRIVALS]; the oldest
     * beyond that are dropped and counted.
     */
    fun record(arrivals: List<Arrival>, nextId: Long, timeMillis: Long): Recorded {
        val all = (arrivals + Arrival(nextId, timeMillis)).sortedWith(ORDER)
        val dropped = (all.size - MAX_ARRIVALS).coerceAtLeast(0)
        return Recorded(all.drop(dropped), nextId + 1, dropped)
    }

    /** The snapshot a check starts from, taken at [nowMillis]. */
    fun snapshot(arrivals: List<Arrival>, nextId: Long, nowMillis: Long): Snapshot =
        Snapshot(
            lastId = nextId - 1,
            nowMillis = nowMillis,
            oldestMillis = arrivals.minOfOrNull { it.timeMillis },
        )

    /**
     * Judges the arrivals recorded before [snapshot], as at its time.
     *
     * [arrivals] and [captured] are the stored values as they are now, so
     * proof saved after the inbox was read still counts (it can only turn a
     * deletion into a read). [inbox] holds the rows the check read; those
     * past [mark] (or all, when [mark] is null: no first run yet) have not
     * been reached by capture and keep an arrival waiting.
     *
     * Closed and deleted arrivals are removed, one entry per verdict (id and
     * time together); waiting, pending and later arrivals stay. Proof that
     * closed an arrival is used up, and the rest is pruned ([prune]).
     *
     * While [captureRunning], nothing is judged or pruned: a capture run part
     * way through may hold a message it has read but not yet saved, which the
     * inbox may no longer show. Every arrival is left for the next check.
     */
    fun judge(
        arrivals: List<Arrival>,
        captured: List<ArrivalMatcher.InboxDate>,
        mark: Mark?,
        inbox: List<ArrivalMatcher.InboxDate>,
        snapshot: Snapshot,
        captureRunning: Boolean = false,
    ): Judged {
        if (captureRunning) {
            return Judged(
                arrivals = arrivals,
                captured = captured,
                result = ArrivalMatcher.Result(emptyList(), emptyList(), emptyList(), emptyList()),
                deferred = arrivals.size,
            )
        }
        val (judgeable, later) = arrivals.partition { it.id <= snapshot.lastId }
        val notYetCaptured = if (mark == null) {
            inbox
        } else {
            inbox.filter { it.inboxId > mark.inboxId || it.dateMillis > mark.dateMillis }
        }

        // The matcher works on times. Each verdict is put back on one judged
        // arrival with that time, in order, so two arrivals in the same
        // millisecond are told apart, and arrivals recorded later are never
        // touched.
        val ordered = judgeable.sortedWith(ORDER)
        val result = ArrivalMatcher.match(
            ordered.map { it.timeMillis },
            captured,
            notYetCaptured,
            snapshot.nowMillis,
        )

        val byTime = HashMap<Long, ArrayDeque<Arrival>>()
        for (arrival in ordered) byTime.getOrPut(arrival.timeMillis) { ArrayDeque() }.addLast(arrival)
        val remaining = arrivals.sortedWith(ORDER).toMutableList()
        fun removeOne(time: Long) {
            // One entry each (id and time together): old entries all share id 0.
            byTime[time]?.removeFirstOrNull()?.let { remaining.remove(it) }
        }
        result.matched.forEach { removeOne(it.arrivalMillis) }
        result.deleted.forEach { removeOne(it) }

        val proofLeft = captured.toMutableList()
        for (match in result.matched) proofLeft.remove(match.captured)

        return Judged(
            arrivals = remaining,
            captured = prune(proofLeft, remaining, snapshot.nowMillis),
            result = result,
            deferred = later.size,
        )
    }

    /**
     * The proof still worth keeping: a row within [ArrivalMatcher.WINDOW_MS]
     * of an arrival still to judge, or no more than [ArrivalMatcher.GRACE_MS]
     * older than [nowMillis] (its arrival may not be recorded yet). Order is
     * kept.
     */
    fun prune(
        captured: List<ArrivalMatcher.InboxDate>,
        arrivals: List<Arrival>,
        nowMillis: Long,
    ): List<ArrivalMatcher.InboxDate> {
        val times = arrivals.map { it.timeMillis }.sorted()
        return captured.filter { row ->
            row.dateMillis >= nowMillis - ArrivalMatcher.GRACE_MS || nearAny(times, row.dateMillis)
        }
    }

    /** Whether some time in [sortedTimes] is within the window of [date]. */
    private fun nearAny(sortedTimes: List<Long>, date: Long): Boolean {
        if (sortedTimes.isEmpty()) return false
        // The first time not earlier than date - window; near if it is not
        // later than date + window.
        var lo = 0
        var hi = sortedTimes.size
        val from = date - ArrivalMatcher.WINDOW_MS
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (sortedTimes[mid] < from) lo = mid + 1 else hi = mid
        }
        return lo < sortedTimes.size && sortedTimes[lo] <= date + ArrivalMatcher.WINDOW_MS
    }
}
