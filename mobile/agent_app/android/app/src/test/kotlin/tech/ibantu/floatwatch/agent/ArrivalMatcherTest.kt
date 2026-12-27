package tech.ibantu.floatwatch.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Unit tests for [ArrivalMatcher], run on the computer (no phone):
 * `cd mobile\agent_app\android` then `.\gradlew.bat testDebugUnitTest`.
 *
 * Every value is an invented time or inbox id; nothing comes from an SMS.
 *
 * "Captured" rows are inbox messages FloatWatch has read and saved; they close
 * an arrival. "Not yet captured" rows are in the inbox but capture has not
 * reached them; they keep an arrival waiting, never close it.
 */
class ArrivalMatcherTest {

    private companion object {
        /** An invented moment in milliseconds; every time below is relative to it. */
        const val T = 1_795_000_000_000L
        const val SECOND = 1_000L
        const val MINUTE = 60 * SECOND
    }

    private fun row(id: Long, dateMillis: Long) = ArrivalMatcher.InboxDate(id, dateMillis)

    private fun match(
        arrivals: List<Long>,
        captured: List<ArrivalMatcher.InboxDate>,
        now: Long,
        notYetCaptured: List<ArrivalMatcher.InboxDate> = emptyList(),
    ) = ArrivalMatcher.match(arrivals, captured, notYetCaptured, now)

    /** The captured row each matched arrival took, arrival time to inbox id. */
    private fun pairs(result: ArrivalMatcher.Result): Map<Long, Long> =
        result.matched.associate { it.arrivalMillis to it.captured.inboxId }

    /** Every arrival given is in exactly one of the four lists. */
    private fun assertAllAccountedFor(arrivals: List<Long>, result: ArrivalMatcher.Result) {
        val out = result.matched.map { it.arrivalMillis } +
            result.waiting + result.pending + result.deleted
        assertEquals(arrivals.sorted(), out.sorted())
    }

    @Test
    fun `1 a captured row 5 s after the arrival closes it`() {
        val arrivals = listOf(T)
        val result = match(arrivals, listOf(row(1, T + 5 * SECOND)), now = T + 10 * SECOND)

        assertEquals(mapOf(T to 1L), pairs(result))
        assertTrue(result.waiting.isEmpty())
        assertTrue(result.pending.isEmpty())
        assertTrue(result.deleted.isEmpty())
        assertAllAccountedFor(arrivals, result)
    }

    @Test
    fun `2 two arrivals 1 s apart with two captured rows are closed one each`() {
        val arrivals = listOf(T, T + SECOND)
        val result = match(
            arrivals,
            listOf(row(1, T + 2 * SECOND), row(2, T + 3 * SECOND)),
            now = T + 10 * SECOND,
        )

        assertEquals(setOf(1L, 2L), result.matched.map { it.captured.inboxId }.toSet())
        assertEquals(2, result.matched.size)
        assertAllAccountedFor(arrivals, result)
    }

    @Test
    fun `3 two arrivals and one captured row while young - one closed, one pending`() {
        val arrivals = listOf(T, T + SECOND)
        val result = match(arrivals, listOf(row(1, T + 2 * SECOND)), now = T + 30 * SECOND)

        assertEquals(1, result.matched.size)
        assertEquals(1, result.pending.size)
        assertTrue(result.deleted.isEmpty())
        assertAllAccountedFor(arrivals, result)
    }

    @Test
    fun `4 two arrivals and one captured row once old - one closed, one deleted`() {
        val arrivals = listOf(T, T + SECOND)
        val result = match(arrivals, listOf(row(1, T + 2 * SECOND)), now = T + 3 * MINUTE)

        assertEquals(1, result.matched.size)
        assertTrue(result.pending.isEmpty())
        assertEquals(1, result.deleted.size)
        assertAllAccountedFor(arrivals, result)
    }

    @Test
    fun `5 nothing found and younger than 2 minutes - pending`() {
        val result = match(listOf(T), emptyList(), now = T + MINUTE)

        assertEquals(listOf(T), result.pending)
        assertTrue(result.matched.isEmpty())
        assertTrue(result.waiting.isEmpty())
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `6 nothing found and older than 2 minutes - deleted`() {
        val result = match(listOf(T), emptyList(), now = T + 3 * MINUTE)

        assertEquals(listOf(T), result.deleted)
        assertTrue(result.matched.isEmpty())
        assertTrue(result.waiting.isEmpty())
        assertTrue(result.pending.isEmpty())
    }

    @Test
    fun `7 a captured row 90 s away does not close the arrival`() {
        val before = match(listOf(T), listOf(row(1, T - 90 * SECOND)), now = T + 3 * MINUTE)
        val after = match(listOf(T), listOf(row(1, T + 90 * SECOND)), now = T + 3 * MINUTE)

        assertTrue(before.matched.isEmpty())
        assertEquals(listOf(T), before.deleted)
        assertTrue(after.matched.isEmpty())
        assertEquals(listOf(T), after.deleted)
    }

    @Test
    fun `8 exactly 60 s away matches, 60_001 ms does not`() {
        val now = T + 3 * MINUTE
        val w = ArrivalMatcher.WINDOW_MS

        assertEquals(60_000L, w)
        assertEquals(1, match(listOf(T), listOf(row(1, T - w)), now).matched.size)
        assertEquals(1, match(listOf(T), listOf(row(1, T + w)), now).matched.size)
        assertTrue(match(listOf(T), listOf(row(1, T - w - 1)), now).matched.isEmpty())
        assertTrue(match(listOf(T), listOf(row(1, T + w + 1)), now).matched.isEmpty())
    }

    @Test
    fun `9 nothing found at exactly 2 minutes is pending, 1 ms later deleted`() {
        val atEdge = match(listOf(T), emptyList(), now = T + ArrivalMatcher.GRACE_MS)
        val pastEdge = match(listOf(T), emptyList(), now = T + ArrivalMatcher.GRACE_MS + 1)

        assertEquals(120_000L, ArrivalMatcher.GRACE_MS)
        assertEquals(listOf(T), atEdge.pending)
        assertTrue(atEdge.deleted.isEmpty())
        assertTrue(pastEdge.pending.isEmpty())
        assertEquals(listOf(T), pastEdge.deleted)
    }

    @Test
    fun `10 the same captured row given twice closes only one arrival`() {
        // One message, saved once, must never stand for two arrivals.
        val arrivals = listOf(T, T + SECOND)
        val result = match(
            arrivals,
            listOf(row(1, T + 2 * SECOND), row(1, T + 2 * SECOND)),
            now = T + 3 * MINUTE,
        )

        assertEquals(1, result.matched.size)
        assertEquals(1, result.deleted.size)
        assertAllAccountedFor(arrivals, result)
    }

    @Test
    fun `11 time order closes both where closest first would leave one out`() {
        // Closest first would give the 30 s row to the 0 s arrival and leave
        // the 60 s arrival with nothing. In time order both are closed.
        val result = match(
            listOf(T, T + 60 * SECOND),
            listOf(row(1, T - 50 * SECOND), row(2, T + 30 * SECOND)),
            now = T + 5 * MINUTE,
        )

        assertEquals(mapOf(T to 1L, (T + 60 * SECOND) to 2L), pairs(result))
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `12 empty inputs give empty results and never throw`() {
        val results = listOf(
            match(emptyList(), listOf(row(1, T)), now = T),
            match(emptyList(), emptyList(), now = T),
            match(emptyList(), emptyList(), now = T, notYetCaptured = listOf(row(2, T))),
        )

        for (result in results) {
            assertTrue(result.matched.isEmpty())
            assertTrue(result.waiting.isEmpty())
            assertTrue(result.pending.isEmpty())
            assertTrue(result.deleted.isEmpty())
        }
    }

    @Test
    fun `13 inputs given out of order give the same result as in order`() {
        val arrivals = listOf(T, T + 60 * SECOND, T + 10 * MINUTE, T + 15 * MINUTE)
        val captured = listOf(row(1, T - 50 * SECOND), row(2, T + 30 * SECOND))
        val notYet = listOf(row(3, T + 15 * MINUTE + 2 * SECOND))
        val now = T + 20 * MINUTE

        val inOrder = match(arrivals, captured, now, notYet)
        val shuffled = match(arrivals.reversed(), captured.reversed(), now, notYet.reversed())

        assertEquals(pairs(inOrder), pairs(shuffled))
        assertEquals(inOrder.waiting.sorted(), shuffled.waiting.sorted())
        assertEquals(inOrder.pending.sorted(), shuffled.pending.sorted())
        assertEquals(inOrder.deleted.sorted(), shuffled.deleted.sorted())
        assertEquals(listOf(T + 10 * MINUTE), inOrder.deleted)
        assertEquals(listOf(T + 15 * MINUTE), inOrder.waiting)
    }

    @Test
    fun `14 an arrival in the future (clock moved back) stays pending`() {
        val result = match(listOf(T + 10 * MINUTE), emptyList(), now = T)

        assertEquals(listOf(T + 10 * MINUTE), result.pending)
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `15 an inbox id reused with a new time is a different message`() {
        // Message 1 at T was captured; it was deleted and Android gave the
        // next message the same id 1, at a new time. Both are real rows.
        val arrivals = listOf(T, T + 5 * MINUTE)
        val result = match(
            arrivals,
            listOf(row(1, T + 2 * SECOND), row(1, T + 5 * MINUTE + 2 * SECOND)),
            now = T + 8 * MINUTE,
        )

        assertEquals(2, result.matched.size)
        assertTrue(result.deleted.isEmpty())
        assertAllAccountedFor(arrivals, result)
    }

    @Test
    fun `16 a row not yet captured keeps an old arrival waiting, never deleted`() {
        // Capture is late: the message is in the inbox but not read yet.
        val result = match(
            listOf(T),
            emptyList(),
            now = T + 10 * MINUTE,
            notYetCaptured = listOf(row(1, T + 2 * SECOND)),
        )

        assertEquals(listOf(T), result.waiting)
        assertTrue(result.matched.isEmpty())
        assertTrue(result.pending.isEmpty())
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `17 a row not yet captured keeps a young arrival waiting too`() {
        val result = match(
            listOf(T),
            emptyList(),
            now = T + 10 * SECOND,
            notYetCaptured = listOf(row(1, T + 2 * SECOND)),
        )

        assertEquals(listOf(T), result.waiting)
        assertTrue(result.pending.isEmpty())
    }

    @Test
    fun `18 one row not yet captured holds only one arrival`() {
        val arrivals = listOf(T, T + SECOND)
        val result = match(
            arrivals,
            emptyList(),
            now = T + 3 * MINUTE,
            notYetCaptured = listOf(row(1, T + 2 * SECOND)),
        )

        assertEquals(1, result.waiting.size)
        assertEquals(1, result.deleted.size)
        assertAllAccountedFor(arrivals, result)
    }

    @Test
    fun `19 a captured row closes first, leaving the uncaptured row for the next arrival`() {
        val arrivals = listOf(T, T + SECOND)
        val result = match(
            arrivals,
            listOf(row(1, T + 2 * SECOND)),
            now = T + 3 * MINUTE,
            notYetCaptured = listOf(row(2, T + 3 * SECOND)),
        )

        assertEquals(1, result.matched.size)
        assertEquals(1, result.waiting.size)
        assertTrue(result.deleted.isEmpty())
        assertAllAccountedFor(arrivals, result)
    }

    @Test
    fun `20 a row not yet captured 90 s away does not hold the arrival`() {
        val result = match(
            listOf(T),
            emptyList(),
            now = T + 3 * MINUTE,
            notYetCaptured = listOf(row(1, T + 90 * SECOND)),
        )

        assertTrue(result.waiting.isEmpty())
        assertEquals(listOf(T), result.deleted)
    }

    @Test
    fun `21 a row both captured and listed as not yet captured only closes`() {
        // Should the caller pass the same row in both lists, it counts as read.
        val result = match(
            listOf(T, T + SECOND),
            listOf(row(1, T + 2 * SECOND)),
            now = T + 3 * MINUTE,
            notYetCaptured = listOf(row(1, T + 2 * SECOND)),
        )

        assertEquals(1, result.matched.size)
        assertTrue(result.waiting.isEmpty())
        assertEquals(1, result.deleted.size)
    }

    @Test
    fun `22 a captured row near two arrivals goes where it leaves no arrival flagged`() {
        // The Messages app saved the first message after the second, so the
        // first (id 2) is still unread while the second (id 1) is captured.
        // The captured row is near both arrivals, the unread one only near
        // the older. Giving the captured row to the older arrival would leave
        // the younger with nothing and flag it; both messages are accounted
        // for, so nothing may be flagged.
        val arrivals = listOf(T, T + 50 * SECOND)
        val result = match(
            arrivals,
            listOf(row(1, T + 40 * SECOND)),
            now = T + 5 * MINUTE,
            notYetCaptured = listOf(row(2, T - 30 * SECOND)),
        )

        assertEquals(listOf(T), result.waiting)
        assertEquals(mapOf(T + 50 * SECOND to 1L), pairs(result))
        assertTrue(result.deleted.isEmpty())
        assertAllAccountedFor(arrivals, result)
    }
}
