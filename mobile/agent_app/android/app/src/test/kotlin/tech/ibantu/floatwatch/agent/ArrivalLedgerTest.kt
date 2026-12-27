package tech.ibantu.floatwatch.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Unit tests for [ArrivalLedger], run on the computer (no phone):
 * `cd mobile\agent_app\android` then `.\gradlew.bat testDebugUnitTest`.
 *
 * Every value is an invented time or id; nothing comes from an SMS.
 *
 * The check works in three steps: a snapshot (the last arrival id given and
 * the time), the inbox read, then judging. These tests play out what can
 * happen between the steps: arrivals recorded during the read, the clock
 * moving, a long pause, capture saving proof, the arrival list overflowing.
 */
class ArrivalLedgerTest {

    private companion object {
        /** An invented moment in milliseconds; every time below is relative to it. */
        const val T = 1_795_000_000_000L
        const val SECOND = 1_000L
        const val MINUTE = 60 * SECOND
    }

    private fun a(id: Long, timeMillis: Long) = ArrivalLedger.Arrival(id, timeMillis)

    private fun row(id: Long, dateMillis: Long) = ArrivalMatcher.InboxDate(id, dateMillis)

    private fun judge(
        arrivals: List<ArrivalLedger.Arrival>,
        snapshot: ArrivalLedger.Snapshot,
        captured: List<ArrivalMatcher.InboxDate> = emptyList(),
        inbox: List<ArrivalMatcher.InboxDate> = emptyList(),
        mark: ArrivalLedger.Mark? = ArrivalLedger.Mark(inboxId = 1_000, dateMillis = T + 60 * MINUTE),
        captureRunning: Boolean = false,
    ) = ArrivalLedger.judge(arrivals, captured, mark, inbox, snapshot, captureRunning)

    @Test
    fun `1 recording gives increasing ids and keeps only the time`() {
        val first = ArrivalLedger.record(emptyList(), nextId = 1, timeMillis = T)
        val second = ArrivalLedger.record(first.arrivals, first.nextId, T + SECOND)

        assertEquals(listOf(a(1, T)), first.arrivals)
        assertEquals(2L, first.nextId)
        assertEquals(listOf(a(1, T), a(2, T + SECOND)), second.arrivals)
        assertEquals(3L, second.nextId)
        assertEquals(0, second.dropped)
    }

    @Test
    fun `2 the list holds at most 500, dropping the oldest and counting them`() {
        val full = (1L..500L).map { a(it, T + it * SECOND) }
        val recorded = ArrivalLedger.record(full, nextId = 501, timeMillis = T + 1_000 * SECOND)

        assertEquals(500, ArrivalLedger.MAX_ARRIVALS)
        assertEquals(500, recorded.arrivals.size)
        assertEquals(2L, recorded.arrivals.first().id)
        assertEquals(501L, recorded.arrivals.last().id)
        assertEquals(1, recorded.dropped)
    }

    @Test
    fun `3 clock moved back - an arrival recorded after the snapshot is not judged`() {
        val before = listOf(a(1, T))
        val snapshot = ArrivalLedger.snapshot(before, nextId = 2, nowMillis = T + 10 * SECOND)
        // During the inbox read the clock moves back 10 minutes and a new
        // arrival is recorded. By its time it looks long past its grace.
        val now = ArrivalLedger.record(before, nextId = 2, timeMillis = T - 10 * MINUTE).arrivals

        val judged = judge(now, snapshot, captured = listOf(row(1, T + 2 * SECOND)))

        assertEquals(1, judged.result.matched.size)
        assertTrue(judged.result.deleted.isEmpty())
        assertEquals(1, judged.deferred)
        assertEquals(listOf(a(2, T - 10 * MINUTE)), judged.arrivals)
    }

    @Test
    fun `4 clock moved forward or a long pause - an arrival recorded during the read is not judged`() {
        val before = listOf(a(1, T))
        val snapshot = ArrivalLedger.snapshot(before, nextId = 2, nowMillis = T + 3 * MINUTE)
        // Recorded during the read; then the phone sleeps, or the clock jumps
        // an hour, before the locked step. Its row is in no list yet.
        val withNew = ArrivalLedger.record(before, nextId = 2, timeMillis = T + 3 * MINUTE).arrivals
        val jumped = ArrivalLedger.record(withNew, nextId = 3, timeMillis = T + 70 * MINUTE).arrivals

        val judged = judge(jumped, snapshot, captured = listOf(row(1, T + 2 * SECOND)))

        assertEquals(1, judged.result.matched.size)
        assertTrue(judged.result.deleted.isEmpty())
        assertEquals(2, judged.deferred)
        assertEquals(listOf(2L, 3L), judged.arrivals.map { it.id })
    }

    @Test
    fun `5 long pause - an arrival young at the snapshot stays pending however late it is judged`() {
        // Recorded just before the read; its row was saved just after the read
        // started, so the inbox list lacks it. Judging uses the snapshot's
        // time, never a later clock.
        val arrivals = listOf(a(1, T))
        val snapshot = ArrivalLedger.snapshot(arrivals, nextId = 2, nowMillis = T + 30 * SECOND)

        val judged = judge(arrivals, snapshot)

        assertEquals(listOf(T), judged.result.pending)
        assertTrue(judged.result.deleted.isEmpty())
        assertEquals(arrivals, judged.arrivals)
    }

    @Test
    fun `6 long pause with capture in between - proof saved after the read closes the arrival`() {
        val arrivals = listOf(a(1, T))
        val snapshot = ArrivalLedger.snapshot(arrivals, nextId = 2, nowMillis = T + 3 * MINUTE)
        // The inbox read found nothing (the message was deleted), but capture
        // had saved it during the pause.
        val judged = judge(arrivals, snapshot, captured = listOf(row(7, T + 2 * SECOND)))

        assertEquals(1, judged.result.matched.size)
        assertTrue(judged.result.deleted.isEmpty())
        assertTrue(judged.arrivals.isEmpty())
    }

    @Test
    fun `7 two arrivals in the same millisecond - only the one inside the snapshot is judged`() {
        val before = listOf(a(1, T))
        val snapshot = ArrivalLedger.snapshot(before, nextId = 2, nowMillis = T + 3 * MINUTE)
        val now = ArrivalLedger.record(before, nextId = 2, timeMillis = T).arrivals

        val judged = judge(now, snapshot)

        assertEquals(listOf(T), judged.result.deleted)
        assertEquals(1, judged.deferred)
        assertEquals(listOf(a(2, T)), judged.arrivals)
    }

    @Test
    fun `8 an arrival dropped by the cap after the snapshot is neither judged nor counted`() {
        val before = listOf(a(1, T), a(2, T + SECOND))
        val snapshot = ArrivalLedger.snapshot(before, nextId = 3, nowMillis = T + 3 * MINUTE)
        // Arrival 1 was pushed out of a full list during the read.
        val now = listOf(a(2, T + SECOND), a(3, T + 3 * MINUTE))

        val judged = judge(now, snapshot)

        assertEquals(listOf(T + SECOND), judged.result.deleted)
        assertEquals(1, judged.deferred)
        assertEquals(listOf(a(3, T + 3 * MINUTE)), judged.arrivals)
    }

    @Test
    fun `9 an arrival stored before ids existed (id 0) is judged`() {
        val arrivals = listOf(a(0, T))
        val snapshot = ArrivalLedger.snapshot(arrivals, nextId = 1, nowMillis = T + 3 * MINUTE)

        val judged = judge(arrivals, snapshot)

        assertEquals(listOf(T), judged.result.deleted)
        assertEquals(0, judged.deferred)
        assertTrue(judged.arrivals.isEmpty())
    }

    @Test
    fun `10 proof is kept only near an arrival still to judge, or while fresh`() {
        val arrivals = listOf(a(1, T)) // an old arrival, still waiting
        val near = row(1, T + 30 * SECOND)
        val far = row(2, T + 10 * MINUTE)
        val fresh = row(3, T + 19 * MINUTE + 30 * SECOND)

        val kept = ArrivalLedger.prune(listOf(near, far, fresh), arrivals, nowMillis = T + 20 * MINUTE)

        assertEquals(listOf(near, fresh), kept)
    }

    @Test
    fun `11 a captured row that closed an arrival is used up, unrelated old proof is dropped`() {
        val arrivals = listOf(a(1, T))
        val snapshot = ArrivalLedger.snapshot(arrivals, nextId = 2, nowMillis = T + 3 * MINUTE)
        val used = row(1, T + 2 * SECOND)
        val unrelated = row(2, T - 10 * MINUTE)

        val judged = judge(arrivals, snapshot, captured = listOf(used, unrelated))

        assertEquals(1, judged.result.matched.size)
        assertTrue(judged.captured.isEmpty())
    }

    @Test
    fun `12 a row capture has not reached keeps the arrival waiting, and it stays`() {
        val arrivals = listOf(a(1, T))
        val snapshot = ArrivalLedger.snapshot(arrivals, nextId = 2, nowMillis = T + 10 * MINUTE)
        val mark = ArrivalLedger.Mark(inboxId = 50, dateMillis = T - MINUTE)

        val judged = judge(arrivals, snapshot, inbox = listOf(row(51, T + 2 * SECOND)), mark = mark)

        assertEquals(listOf(T), judged.result.waiting)
        assertTrue(judged.result.deleted.isEmpty())
        assertEquals(arrivals, judged.arrivals)
    }

    @Test
    fun `13 a row already passed by the capture position does not keep the arrival waiting`() {
        // Passed by both marks but with no proof: old history, never read.
        val arrivals = listOf(a(1, T))
        val snapshot = ArrivalLedger.snapshot(arrivals, nextId = 2, nowMillis = T + 10 * MINUTE)
        val mark = ArrivalLedger.Mark(inboxId = 60, dateMillis = T + MINUTE)

        val judged = judge(arrivals, snapshot, inbox = listOf(row(51, T + 2 * SECOND)), mark = mark)

        assertTrue(judged.result.waiting.isEmpty())
        assertEquals(listOf(T), judged.result.deleted)
    }

    @Test
    fun `14 before the first run every inbox row counts as not yet captured`() {
        val arrivals = listOf(a(1, T))
        val snapshot = ArrivalLedger.snapshot(arrivals, nextId = 2, nowMillis = T + 10 * MINUTE)

        val judged = judge(arrivals, snapshot, inbox = listOf(row(51, T + 2 * SECOND)), mark = null)

        assertEquals(listOf(T), judged.result.waiting)
    }

    @Test
    fun `15 the snapshot gives the last id handed out, its time and the oldest arrival`() {
        val snapshot = ArrivalLedger.snapshot(
            listOf(a(4, T + MINUTE), a(3, T)),
            nextId = 5,
            nowMillis = T + 2 * MINUTE,
        )
        val empty = ArrivalLedger.snapshot(emptyList(), nextId = 9, nowMillis = T)

        assertEquals(4L, snapshot.lastId)
        assertEquals(T + 2 * MINUTE, snapshot.nowMillis)
        assertEquals(T, snapshot.oldestMillis)
        assertEquals(null, empty.oldestMillis)
    }

    @Test
    fun `16 while a capture run is in progress nothing is judged, counted or dropped`() {
        // Capture may hold a message it has read but not yet saved; the inbox
        // read may no longer show it. Every arrival waits for the next check.
        val arrivals = listOf(a(1, T), a(2, T + SECOND))
        val snapshot = ArrivalLedger.snapshot(arrivals, nextId = 3, nowMillis = T + 10 * MINUTE)
        val captured = listOf(row(1, T + 2 * SECOND), row(2, T - 30 * MINUTE))

        val judged = judge(arrivals, snapshot, captured = captured, captureRunning = true)

        assertTrue(judged.result.matched.isEmpty())
        assertTrue(judged.result.waiting.isEmpty())
        assertTrue(judged.result.pending.isEmpty())
        assertTrue(judged.result.deleted.isEmpty())
        assertEquals(2, judged.deferred)
        assertEquals(arrivals, judged.arrivals)
        assertEquals(captured, judged.captured)
    }

    @Test
    fun `17 clock moved back - a deferred arrival keeps its proof for the next check`() {
        // Arrival 1 at +100 s is in the snapshot. Arrival 2 is recorded after
        // it, but the clock moved back, so its time (+30 s) is earlier. Capture
        // saved both messages: +45 s (arrival 2's) and +100 s (arrival 1's).
        // Arrival 1 must not take +45 s, or arrival 2 is left with nothing in
        // its window and flagged although both messages were read.
        val first = a(1, T + 100 * SECOND)
        val snapshot = ArrivalLedger.snapshot(listOf(first), nextId = 2, nowMillis = T + 3 * MINUTE)
        val now = ArrivalLedger.record(listOf(first), nextId = 2, timeMillis = T + 30 * SECOND).arrivals
        val captured = listOf(row(1, T + 100 * SECOND), row(2, T + 45 * SECOND))

        val judged = judge(now, snapshot, captured = captured)

        assertEquals(1L, judged.result.matched.single().captured.inboxId)
        assertTrue(judged.result.deleted.isEmpty())
        assertEquals(1, judged.deferred)
        assertEquals(listOf(a(2, T + 30 * SECOND)), judged.arrivals)
        assertEquals(listOf(row(2, T + 45 * SECOND)), judged.captured)

        // The next check judges arrival 2 with the proof kept for it.
        val next = ArrivalLedger.snapshot(judged.arrivals, nextId = 3, nowMillis = T + 5 * MINUTE)
        val again = judge(judged.arrivals, next, captured = judged.captured)

        assertEquals(2L, again.result.matched.single().captured.inboxId)
        assertTrue(again.result.deleted.isEmpty())
        assertTrue(again.arrivals.isEmpty())
    }

    @Test
    fun `18 clock moved back - a deferred arrival whose row was not read cannot get a judged arrival flagged`() {
        // Arrival 1 at +100 s is in the snapshot; its message (+55 s) was
        // captured. Arrival 2 is recorded after the snapshot, but the clock
        // moved back, so its time is +0 s. Its own message (-50 s) is still in
        // the inbox but below where this check's read started (2 minutes
        // before +100 s), so this check never saw it. Arrival 2 is older and
        // picks first, taking +55 s; arrival 1 would then look deleted.
        val first = a(1, T + 100 * SECOND)
        val snapshot = ArrivalLedger.snapshot(listOf(first), nextId = 2, nowMillis = T + 5 * MINUTE)
        val now = ArrivalLedger.record(listOf(first), nextId = 2, timeMillis = T).arrivals
        val captured = listOf(row(1, T + 55 * SECOND))

        val judged = judge(now, snapshot, captured = captured)

        // Arrival 1 is held for a fresh read, not flagged.
        assertTrue(judged.result.deleted.isEmpty())
        assertTrue(judged.result.matched.isEmpty())
        assertEquals(2, judged.deferred)
        assertEquals(listOf(a(2, T), first), judged.arrivals)
        assertEquals(captured, judged.captured)

        // The next check reads from 2 minutes before +0 s, so it sees arrival
        // 2's message, which capture has not reached yet.
        val next = ArrivalLedger.snapshot(judged.arrivals, nextId = 3, nowMillis = T + 6 * MINUTE)
        val again = judge(
            judged.arrivals,
            next,
            captured = judged.captured,
            inbox = listOf(row(51, T - 50 * SECOND)),
            mark = ArrivalLedger.Mark(inboxId = 50, dateMillis = T - 10 * MINUTE),
        )

        assertEquals(1L, again.result.matched.single().captured.inboxId)
        assertEquals(listOf(T), again.result.waiting)
        assertTrue(again.result.deleted.isEmpty())
        assertEquals(0, again.deferred)
        assertEquals(listOf(a(2, T)), again.arrivals)
    }
}
