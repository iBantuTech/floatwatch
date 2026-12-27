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
     * check: recorded after the snapshot, held back because only those made
     * it look deleted, or every arrival while a capture run was in progress.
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
     * Arrivals recorded after the snapshot take part in the matching, so no
     * judged arrival can take their proof, but get no verdict until the next
     * check; a message one of them took is not used up.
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
        val notYetCaptured = if (mark == null) {
            inbox
        } else {
            inbox.filter { it.inboxId > mark.inboxId || it.dateMillis > mark.dateMillis }
        }

        // Every arrival takes part in the matching, those recorded after the
        // snapshot too, so no judged arrival can take a message that belongs
        // to one of them (possible after the clock moved back). Only arrivals
        // inside the snapshot get a verdict; each outcome lines up with its
        // arrival, so arrivals in the same millisecond stay apart.
        val ordered = arrivals.sortedWith(ORDER)
        val outcomes = ArrivalMatcher.judgeEach(
            ordered.map { it.timeMillis },
            captured,
            notYetCaptured,
            snapshot.nowMillis,
        )

        // The same match with the snapshot's arrivals only. Every row near one
        // of them is in the inbox read (it starts 2 minutes before the oldest),
        // so this is accurate for them. A deferred arrival's own row may not
        // have been read, so it may hold a deletion back, never cause one: an
        // arrival deleted only when the deferred ones take part waits for a
        // fresh read. Skipped when nothing is deferred (it would be the same).
        val inSnapshot = ordered.filter { it.id <= snapshot.lastId }
        val ownOutcomes = if (inSnapshot.size == ordered.size) {
            outcomes
        } else {
            ArrivalMatcher.judgeEach(
                inSnapshot.map { it.timeMillis },
                captured,
                notYetCaptured,
                snapshot.nowMillis,
            )
        }
        var own = 0 // index into inSnapshot and ownOutcomes

        val remaining = ArrayList<Arrival>()
        val proofLeft = captured.toMutableList()
        val matched = ArrayList<ArrivalMatcher.Match>()
        val waiting = ArrayList<Long>()
        val pending = ArrayList<Long>()
        val deleted = ArrayList<Long>()
        var deferred = 0
        for ((i, arrival) in ordered.withIndex()) {
            val outcome = outcomes[i]
            if (arrival.id > snapshot.lastId) {
                // Recorded after the snapshot: no verdict yet, and the
                // message it took stays as its proof.
                remaining.add(arrival)
                deferred++
                continue
            }
            val ownKind = ownOutcomes[own++].kind
            if (outcome.kind == ArrivalMatcher.Kind.DELETED && ownKind != ArrivalMatcher.Kind.DELETED) {
                // Deleted only because a deferred arrival took its message:
                // no verdict until a fresh read.
                remaining.add(arrival)
                deferred++
                continue
            }
            when (outcome.kind) {
                ArrivalMatcher.Kind.MATCHED -> {
                    val row = outcome.row
                    if (row != null) {
                        matched.add(ArrivalMatcher.Match(arrival.timeMillis, row))
                        proofLeft.remove(row)
                    } else {
                        remaining.add(arrival) // cannot happen; never drop an arrival unjudged
                    }
                }
                ArrivalMatcher.Kind.WAITING -> {
                    waiting.add(arrival.timeMillis)
                    remaining.add(arrival)
                }
                ArrivalMatcher.Kind.PENDING -> {
                    pending.add(arrival.timeMillis)
                    remaining.add(arrival)
                }
                ArrivalMatcher.Kind.DELETED -> deleted.add(arrival.timeMillis)
            }
        }

        return Judged(
            arrivals = remaining,
            captured = prune(proofLeft, remaining, snapshot.nowMillis),
            result = ArrivalMatcher.Result(matched, waiting, pending, deleted),
            deferred = deferred,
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
