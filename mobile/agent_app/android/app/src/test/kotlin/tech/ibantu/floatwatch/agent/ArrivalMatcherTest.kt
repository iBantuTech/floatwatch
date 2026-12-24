package tech.ibantu.floatwatch.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Unit tests for [ArrivalMatcher], run on the computer (no phone):
 * `cd mobile\agent_app\android` then `.\gradlew.bat testDebugUnitTest`.
 *
 * Every value is an invented time or inbox id; nothing comes from an SMS.
 */
class ArrivalMatcherTest {

    private companion object {
        /** An invented moment in milliseconds; every time below is relative to it. */
        const val T = 1_795_000_000_000L
        const val SECOND = 1_000L
        const val MINUTE = 60 * SECOND
    }

    private fun inbox(id: Long, dateMillis: Long) = ArrivalMatcher.InboxDate(id, dateMillis)

    private fun match(
        arrivals: List<Long>,
        inbox: List<ArrivalMatcher.InboxDate>,
        now: Long,
        alreadyMatched: Set<ArrivalMatcher.InboxDate> = emptySet(),
    ) = ArrivalMatcher.match(arrivals, inbox, alreadyMatched, now)

    /** The inbox ids each matched arrival took, arrival time to id. */
    private fun pairs(result: ArrivalMatcher.Result): Map<Long, Long> =
        result.matched.associate { it.arrivalMillis to it.inbox.inboxId }

    @Test
    fun `1 an inbox message 5 s after the arrival is matched`() {
        val result = match(listOf(T), listOf(inbox(1, T + 5 * SECOND)), now = T + 10 * SECOND)

        assertEquals(mapOf(T to 1L), pairs(result))
        assertTrue(result.pending.isEmpty())
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `2 two arrivals 1 s apart with two inbox messages are matched one each`() {
        val result = match(
            listOf(T, T + SECOND),
            listOf(inbox(1, T + 2 * SECOND), inbox(2, T + 3 * SECOND)),
            now = T + 10 * SECOND,
        )

        assertEquals(2, result.matched.size)
        assertEquals(setOf(1L, 2L), result.matched.map { it.inbox.inboxId }.toSet())
        assertTrue(result.pending.isEmpty())
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `3 two arrivals and one inbox message while young - one matched, one pending`() {
        val result = match(
            listOf(T, T + SECOND),
            listOf(inbox(1, T + 2 * SECOND)),
            now = T + 30 * SECOND,
        )

        assertEquals(1, result.matched.size)
        assertEquals(1, result.pending.size)
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `4 two arrivals and one inbox message once old - one matched, one deleted`() {
        val result = match(
            listOf(T, T + SECOND),
            listOf(inbox(1, T + 2 * SECOND)),
            now = T + 3 * MINUTE,
        )

        assertEquals(1, result.matched.size)
        assertTrue(result.pending.isEmpty())
        assertEquals(1, result.deleted.size)
    }

    @Test
    fun `5 no inbox message and younger than 2 minutes - pending`() {
        val result = match(listOf(T), emptyList(), now = T + MINUTE)

        assertTrue(result.matched.isEmpty())
        assertEquals(listOf(T), result.pending)
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `6 no inbox message and older than 2 minutes - deleted`() {
        val result = match(listOf(T), emptyList(), now = T + 3 * MINUTE)

        assertTrue(result.matched.isEmpty())
        assertTrue(result.pending.isEmpty())
        assertEquals(listOf(T), result.deleted)
    }

    @Test
    fun `7 an inbox message 90 s away does not match`() {
        val before = match(listOf(T), listOf(inbox(1, T - 90 * SECOND)), now = T + 3 * MINUTE)
        val after = match(listOf(T), listOf(inbox(1, T + 90 * SECOND)), now = T + 3 * MINUTE)

        assertTrue(before.matched.isEmpty())
        assertEquals(listOf(T), before.deleted)
        assertTrue(after.matched.isEmpty())
        assertEquals(listOf(T), after.deleted)
    }

    @Test
    fun `8 exactly 60 s away matches, 60_001 ms does not`() {
        val now = T + 3 * MINUTE
        val edgeBefore = match(listOf(T), listOf(inbox(1, T - ArrivalMatcher.WINDOW_MS)), now)
        val edgeAfter = match(listOf(T), listOf(inbox(1, T + ArrivalMatcher.WINDOW_MS)), now)
        val pastBefore = match(listOf(T), listOf(inbox(1, T - ArrivalMatcher.WINDOW_MS - 1)), now)
        val pastAfter = match(listOf(T), listOf(inbox(1, T + ArrivalMatcher.WINDOW_MS + 1)), now)

        assertEquals(60_000L, ArrivalMatcher.WINDOW_MS)
        assertEquals(1, edgeBefore.matched.size)
        assertEquals(1, edgeAfter.matched.size)
        assertTrue(pastBefore.matched.isEmpty())
        assertTrue(pastAfter.matched.isEmpty())
    }

    @Test
    fun `9 unmatched at exactly 2 minutes is pending, 1 ms later deleted`() {
        val atEdge = match(listOf(T), emptyList(), now = T + ArrivalMatcher.GRACE_MS)
        val pastEdge = match(listOf(T), emptyList(), now = T + ArrivalMatcher.GRACE_MS + 1)

        assertEquals(120_000L, ArrivalMatcher.GRACE_MS)
        assertEquals(listOf(T), atEdge.pending)
        assertTrue(atEdge.deleted.isEmpty())
        assertTrue(pastEdge.pending.isEmpty())
        assertEquals(listOf(T), pastEdge.deleted)
    }

    @Test
    fun `10 an inbox message already matched in an earlier run is not used again`() {
        // Message 1 was matched to an earlier arrival and that arrival removed.
        // This arrival's own message was deleted, so it must not take message 1.
        val result = match(
            listOf(T + 30 * SECOND),
            listOf(inbox(1, T)),
            now = T + 3 * MINUTE,
            alreadyMatched = setOf(inbox(1, T)),
        )

        assertTrue(result.matched.isEmpty())
        assertEquals(listOf(T + 30 * SECOND), result.deleted)
    }

    @Test
    fun `11 time order matches both where closest first would leave one out`() {
        // Closest first would give the 30 s message to the 0 s arrival and
        // leave the 60 s arrival with nothing. In time order both match.
        val result = match(
            listOf(T, T + 60 * SECOND),
            listOf(inbox(1, T - 50 * SECOND), inbox(2, T + 30 * SECOND)),
            now = T + 5 * MINUTE,
        )

        assertEquals(mapOf(T to 1L, (T + 60 * SECOND) to 2L), pairs(result))
        assertTrue(result.pending.isEmpty())
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `12 empty inputs give empty results and never throw`() {
        val inboxOnly = match(emptyList(), listOf(inbox(1, T)), now = T)
        val nothing = match(emptyList(), emptyList(), now = T)
        val usedOnly = match(
            emptyList(),
            emptyList(),
            now = T,
            alreadyMatched = setOf(inbox(1, T), inbox(2, T)),
        )

        for (result in listOf(inboxOnly, nothing, usedOnly)) {
            assertTrue(result.matched.isEmpty())
            assertTrue(result.pending.isEmpty())
            assertTrue(result.deleted.isEmpty())
        }
    }

    @Test
    fun `13 arrivals and inbox given out of order give the same result as in order`() {
        val arrivals = listOf(T, T + 60 * SECOND, T + 10 * MINUTE)
        val messages = listOf(inbox(1, T - 50 * SECOND), inbox(2, T + 30 * SECOND))
        val now = T + 20 * MINUTE

        val inOrder = match(arrivals, messages, now)
        val shuffled = match(arrivals.reversed(), messages.reversed(), now)

        assertEquals(pairs(inOrder), pairs(shuffled))
        assertEquals(inOrder.pending.sorted(), shuffled.pending.sorted())
        assertEquals(inOrder.deleted.sorted(), shuffled.deleted.sorted())
        assertEquals(listOf(T + 10 * MINUTE), inOrder.deleted)
    }

    @Test
    fun `14 an unmatched arrival in the future (clock moved back) stays pending`() {
        val result = match(listOf(T + 10 * MINUTE), emptyList(), now = T)

        assertTrue(result.matched.isEmpty())
        assertEquals(listOf(T + 10 * MINUTE), result.pending)
        assertTrue(result.deleted.isEmpty())
    }

    @Test
    fun `15 an inbox id reused with a new time is a new message and is matched`() {
        // Message 1 at T was matched earlier, then deleted. Android gave the
        // next message the same id 1, at a new time. It must still match.
        val result = match(
            listOf(T + 5 * MINUTE),
            listOf(inbox(1, T + 5 * MINUTE + 2 * SECOND)),
            now = T + 8 * MINUTE,
            alreadyMatched = setOf(inbox(1, T)),
        )

        assertEquals(mapOf((T + 5 * MINUTE) to 1L), pairs(result))
        assertTrue(result.pending.isEmpty())
        assertTrue(result.deleted.isEmpty())
    }
}
