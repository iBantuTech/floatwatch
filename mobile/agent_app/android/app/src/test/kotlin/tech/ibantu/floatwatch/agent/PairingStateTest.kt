package tech.ibantu.floatwatch.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Unit tests for [PairingState], run on the computer (no phone):
 * `cd mobile\agent_app\android` then `.\gradlew.bat testDebugUnitTest`.
 *
 * Every device id, inbox id and time is invented.
 *
 * Capture runs only while the phone is paired. Pairing has two steps:
 * `prepare` keeps the inbox position from just before the claim, and
 * `complete` makes that position the start of capture. Codes and stored names
 * are written out here on purpose, so a change to one fails a test.
 */
class PairingStateTest {

    private companion object {
        /** An invented moment in milliseconds; every time below is relative to it. */
        const val T = 1_795_000_000_000L
        const val MINUTE = 60_000L

        const val A = "aaaaaaaa-0000-4000-8000-000000000001"
        const val B = "bbbbbbbb-0000-4000-8000-000000000002"

        val START_A = CaptureStore.Position(dateMillis = T - MINUTE, inboxId = 40)
        val START_B = CaptureStore.Position(dateMillis = T + 90 * MINUTE, inboxId = 75)

        /** Device A as an earlier device, after [endedA] and a new pairing. */
        val EARLIER_A = PairingState.EarlierDevice(
            deviceId = A,
            pairedAtMillis = T,
            endedAtMillis = T + 60 * MINUTE,
            reason = PairingState.EndReason.UNPAIRED,
        )
    }

    private fun pair(
        from: PairingState,
        deviceId: String,
        start: CaptureStore.Position,
        nowMillis: Long,
    ): PairingState = from.prepare(start).state.complete(deviceId, nowMillis).state

    private fun pairedWithA() = pair(PairingState(), A, START_A, T)

    private fun endedA() =
        pairedWithA().end(A, PairingState.EndReason.UNPAIRED, T + 60 * MINUTE)

    // --- A new install, and what is read back from storage -----------------

    @Test
    fun `1 a new install is not paired and captures nothing`() {
        val state = PairingState()

        assertEquals(PairingState.Phase.NOT_PAIRED, state.phase)
        assertNull(state.deviceId)
        assertFalse(state.recordsArrivals)

        val run = state.startRun(position = null)
        assertEquals("not_paired", run.error)
        assertNull(run.deviceId)
        assertNull(run.from)
    }

    @Test
    fun `2 a position left by an earlier build does not make an unpaired phone capture`() {
        assertEquals("not_paired", PairingState().startRun(START_A).error)
    }

    @Test
    fun `3 a missing or unknown stored state counts as not paired`() {
        for (stored in listOf(null, "", "PAIRED", "something else")) {
            val state = PairingState.restore(storedPhase = stored, deviceId = A)
            assertEquals("stored state: $stored", PairingState.Phase.NOT_PAIRED, state.phase)
            assertEquals("not_paired", state.startRun(START_A).error)
        }
    }

    @Test
    fun `4 a stored state without a device id counts as not paired`() {
        for (stored in listOf("paired", "ended")) {
            for (id in listOf(null, "", " ")) {
                val state = PairingState.restore(storedPhase = stored, deviceId = id)
                assertEquals(PairingState.Phase.NOT_PAIRED, state.phase)
                assertFalse(state.recordsArrivals)
            }
        }
    }

    @Test
    fun `5 the stored names of the states and reasons`() {
        assertEquals(
            listOf("not_paired", "paired", "ended"),
            PairingState.Phase.entries.map { it.stored },
        )
        assertEquals(
            listOf("unpaired", "sign_in_lost"),
            PairingState.EndReason.entries.map { it.stored },
        )
    }

    @Test
    fun `6 a paired state is read back as it was saved`() {
        val saved = pairedWithA()
        val restored = PairingState.restore(
            storedPhase = "paired",
            deviceId = A,
            pairedAtMillis = T,
        )
        assertEquals(saved, restored)
    }

    // --- Prepare: the snapshot before the claim ----------------------------

    @Test
    fun `7 prepare keeps the snapshot and does not start capture`() {
        val prepared = PairingState().prepare(START_A)

        assertNull(prepared.error)
        assertEquals(START_A, prepared.state.pendingStart)
        assertEquals(PairingState.Phase.NOT_PAIRED, prepared.state.phase)
        assertFalse(prepared.state.recordsArrivals)
        assertEquals("not_paired", prepared.state.startRun(START_A).error)
    }

    @Test
    fun `8 a second prepare replaces the first snapshot`() {
        val prepared = PairingState().prepare(START_A).state.prepare(START_B)

        assertNull(prepared.error)
        assertEquals(START_B, prepared.state.pendingStart)
    }

    @Test
    fun `9 prepare is refused while paired and changes nothing`() {
        val paired = pairedWithA()
        val refused = paired.prepare(START_B)

        assertEquals("already_paired", refused.error)
        assertEquals(paired, refused.state)
    }

    // --- Complete: the claim worked ----------------------------------------

    @Test
    fun `10 complete pairs the phone and starts from the snapshot`() {
        val done = PairingState().prepare(START_A).state.complete(A, T)

        assertNull(done.error)
        assertEquals(START_A, done.start)
        assertEquals(PairingState.Phase.PAIRED, done.state.phase)
        assertEquals(A, done.state.deviceId)
        assertEquals(T, done.state.pairedAtMillis)
        assertNull(done.state.endedAtMillis)
        assertNull(done.state.endReason)
        assertNull("the snapshot is used up", done.state.pendingStart)
        assertTrue(done.state.earlierDevices.isEmpty())
        assertTrue(done.state.recordsArrivals)
    }

    @Test
    fun `11 the snapshot of an empty inbox is a real start`() {
        val empty = CaptureStore.Position(dateMillis = 0, inboxId = 0)
        val done = PairingState().prepare(empty).state.complete(A, T)

        assertNull(done.error)
        assertEquals(empty, done.start)
        assertNull(done.state.startRun(empty).error)
    }

    @Test
    fun `12 complete without a snapshot is refused and changes nothing`() {
        for (state in listOf(PairingState(), endedA())) {
            val refused = state.complete(B, T + 100 * MINUTE)

            assertEquals("no_start", refused.error)
            assertNull(refused.start)
            assertEquals(state, refused.state)
        }
    }

    @Test
    fun `13 complete again for the same device changes nothing, so the start cannot move`() {
        val paired = pairedWithA()
        val again = paired.complete(A, T + 5 * MINUTE)

        assertNull("a repeat is a success", again.error)
        assertNull("no new start to save", again.start)
        assertEquals(paired, again.state)
    }

    @Test
    fun `14 a late repeat of complete cannot bring an ended device back`() {
        val ended = endedA()
        val late = ended.complete(A, T + 61 * MINUTE)

        assertEquals("bad_device", late.error)
        assertNull(late.start)
        assertEquals(ended, late.state)
    }

    @Test
    fun `15 complete for another device while paired is refused`() {
        val paired = pairedWithA()
        val refused = paired.complete(B, T + 5 * MINUTE)

        assertEquals("no_start", refused.error)
        assertEquals(paired, refused.state)
    }

    // --- End: replaced, unpaired or the sign-in lost -----------------------

    @Test
    fun `16 ending keeps the device id and stops capture`() {
        val ended = endedA()

        assertEquals(PairingState.Phase.ENDED, ended.phase)
        assertEquals(A, ended.deviceId)
        assertEquals(T, ended.pairedAtMillis)
        assertEquals(T + 60 * MINUTE, ended.endedAtMillis)
        assertEquals(PairingState.EndReason.UNPAIRED, ended.endReason)
        assertFalse(ended.recordsArrivals)
        assertEquals("not_paired", ended.startRun(START_A).error)
    }

    @Test
    fun `17 a lost sign-in is kept as its own reason`() {
        val ended = pairedWithA().end(A, PairingState.EndReason.SIGN_IN_LOST, T + MINUTE)

        assertEquals(PairingState.Phase.ENDED, ended.phase)
        assertEquals(PairingState.EndReason.SIGN_IN_LOST, ended.endReason)
    }

    @Test
    fun `18 an old answer about another device ends nothing`() {
        val pairedWithB = pair(endedA(), B, START_B, T + 91 * MINUTE)
        val after = pairedWithB.end(A, PairingState.EndReason.UNPAIRED, T + 92 * MINUTE)

        assertEquals(pairedWithB, after)
    }

    @Test
    fun `19 ending twice keeps the first time and reason`() {
        val ended = endedA()
        val again = ended.end(A, PairingState.EndReason.SIGN_IN_LOST, T + 200 * MINUTE)

        assertEquals(ended, again)
    }

    @Test
    fun `20 a phone that is not paired cannot end`() {
        assertEquals(
            PairingState(),
            PairingState().end(A, PairingState.EndReason.UNPAIRED, T),
        )
    }

    // --- Pairing again -----------------------------------------------------

    @Test
    fun `21 pairing again gives a new device and start and keeps the old device`() {
        val done = endedA().prepare(START_B).state.complete(B, T + 91 * MINUTE)

        assertNull(done.error)
        assertEquals(START_B, done.start)
        assertEquals(PairingState.Phase.PAIRED, done.state.phase)
        assertEquals(B, done.state.deviceId)
        assertEquals(T + 91 * MINUTE, done.state.pairedAtMillis)
        assertNull(done.state.endedAtMillis)
        assertNull(done.state.endReason)
        assertEquals(listOf(EARLIER_A), done.state.earlierDevices)
    }

    @Test
    fun `22 preparing after an end keeps the ended device until the claim works`() {
        val prepared = endedA().prepare(START_B).state

        assertEquals(PairingState.Phase.ENDED, prepared.phase)
        assertEquals(A, prepared.deviceId)
        assertTrue(prepared.earlierDevices.isEmpty())
    }

    @Test
    fun `23 only the newest 10 earlier devices are kept, oldest first`() {
        var state = PairingState()
        for (n in 1..12) {
            state = pair(state, "device-$n", START_A, T + n * MINUTE)
                .end("device-$n", PairingState.EndReason.UNPAIRED, T + n * MINUTE + 1)
        }
        // device-12 is the ended current device, so 11 devices came before it.
        assertEquals(10, PairingState.MAX_EARLIER_DEVICES)
        assertEquals("device-12", state.deviceId)
        assertEquals((2..11).map { "device-$it" }, state.earlierDevices.map { it.deviceId })
    }

    // --- Capture runs and arrivals -----------------------------------------

    @Test
    fun `24 a run while paired gets the device and the saved position`() {
        val moved = CaptureStore.Position(dateMillis = T + MINUTE, inboxId = 44)
        val run = pairedWithA().startRun(moved)

        assertNull(run.error)
        assertEquals(A, run.deviceId)
        assertEquals(moved, run.from)
    }

    @Test
    fun `25 a paired phone without a position does not capture`() {
        val run = pairedWithA().startRun(position = null)

        assertEquals("no_start", run.error)
        assertNull(run.deviceId)
        assertNull(run.from)
    }

    @Test
    fun `26 a run may save while its device is current, also when it has just ended`() {
        assertTrue(pairedWithA().maySave(A))
        assertTrue(endedA().maySave(A))
        assertTrue("a new claim is only under way", endedA().prepare(START_B).state.maySave(A))
    }

    @Test
    fun `27 a run of an old device may not save after a new pairing`() {
        val pairedWithB = pair(endedA(), B, START_B, T + 91 * MINUTE)

        assertFalse(pairedWithB.maySave(A))
        assertTrue(pairedWithB.maySave(B))
        assertFalse(PairingState().maySave(A))
    }

    @Test
    fun `28 arrivals are recorded only while paired`() {
        assertFalse(PairingState().recordsArrivals)
        assertFalse(PairingState().prepare(START_A).state.recordsArrivals)
        assertTrue(pairedWithA().recordsArrivals)
        assertFalse(endedA().recordsArrivals)
        assertTrue(pair(endedA(), B, START_B, T + 91 * MINUTE).recordsArrivals)
    }

    // --- What pairing does with every stored value -------------------------

    private fun keysWith(rule: StoredKey.AtPairing): Set<String> =
        StoredKey.entries.filter { it.atPairing == rule }.map { it.key }.toSet()

    @Test
    fun `29 values that describe the time before pairing are cleared`() {
        assertEquals(
            setOf(
                "total_received",
                "total_parsed",
                "total_unknown",
                "total_duplicates",
                "total_by_type",
                "last_run_at",
                "last_run_trigger",
                "last_run_received",
                "last_error",
                "last_reference",
                "last_capture_at",
                "pending_arrivals",
                "captured_rows",
                "recent_matches",
                "deleted_before_read",
                "last_deleted_arrival_at",
                "arrivals_overflow",
            ),
            keysWith(StoredKey.AtPairing.CLEARED),
        )
    }

    @Test
    fun `30 the pairing itself writes the start and its own values`() {
        assertEquals(
            setOf(
                "position_set",
                "position_date_millis",
                "position_inbox_id",
                "capture_state",
                "device_id",
                "paired_at",
                "ended_at",
                "end_reason",
                "pending_start_date_millis",
                "pending_start_inbox_id",
                "earlier_devices",
            ),
            keysWith(StoredKey.AtPairing.WRITTEN),
        )
    }

    @Test
    fun `31 only the arrival counter is kept, so an arrival id is never used twice`() {
        assertEquals(setOf("arrival_seq"), keysWith(StoredKey.AtPairing.KEPT))
    }

    @Test
    fun `32 no two stored values share a name`() {
        val keys = StoredKey.entries.map { it.key }
        assertEquals(keys.size, keys.toSet().size)
    }

    // --- Saved and read back, compared as a whole --------------------------

    @Test
    fun `33 not paired with a snapshot is read back, so a killed claim can finish`() {
        val restored = PairingState.restore(
            storedPhase = "not_paired",
            deviceId = null,
            pendingStart = START_A,
        )

        assertEquals(PairingState().prepare(START_A).state, restored)
        assertEquals(START_A, restored.complete(A, T).start)
    }

    @Test
    fun `34 ended is read back with its time, reason, snapshot and earlier devices`() {
        val saved = pair(endedA(), B, START_B, T + 91 * MINUTE)
            .end(B, PairingState.EndReason.SIGN_IN_LOST, T + 95 * MINUTE)
            .prepare(START_A).state
        val restored = PairingState.restore(
            storedPhase = "ended",
            deviceId = B,
            pairedAtMillis = T + 91 * MINUTE,
            endedAtMillis = T + 95 * MINUTE,
            storedEndReason = "sign_in_lost",
            pendingStart = START_A,
            earlierDevices = listOf(EARLIER_A),
        )

        assertEquals(saved, restored)
        assertFalse(restored.recordsArrivals)
    }

    @Test
    fun `35 paired is read back with its earlier devices`() {
        val restored = PairingState.restore(
            storedPhase = "paired",
            deviceId = B,
            pairedAtMillis = T + 91 * MINUTE,
            earlierDevices = listOf(EARLIER_A),
        )

        assertEquals(pair(endedA(), B, START_B, T + 91 * MINUTE), restored)
    }

    @Test
    fun `36 ended with a missing or unknown reason stays ended`() {
        for (reason in listOf(null, "", "something else")) {
            val state = PairingState.restore(
                storedPhase = "ended",
                deviceId = A,
                pairedAtMillis = T,
                endedAtMillis = T + 60 * MINUTE,
                storedEndReason = reason,
            )
            assertEquals("stored reason: $reason", PairingState.Phase.ENDED, state.phase)
            assertEquals(A, state.deviceId)
            assertNull(state.endReason)
            assertEquals("not_paired", state.startRun(START_A).error)
        }
    }

    // --- Device ids that complete must refuse ------------------------------

    @Test
    fun `37 a new snapshot does not let the ended device come back`() {
        val prepared = endedA().prepare(START_B).state
        val refused = prepared.complete(A, T + 91 * MINUTE)

        assertEquals("bad_device", refused.error)
        assertNull(refused.start)
        assertEquals("the snapshot stays too", prepared, refused.state)
    }

    @Test
    fun `38 a new snapshot does not let an earlier device come back`() {
        val prepared = pair(endedA(), B, START_B, T + 91 * MINUTE)
            .end(B, PairingState.EndReason.UNPAIRED, T + 95 * MINUTE)
            .prepare(START_B).state
        val refused = prepared.complete(A, T + 96 * MINUTE)

        assertEquals("bad_device", refused.error)
        assertNull(refused.start)
        assertEquals(prepared, refused.state)
    }

    @Test
    fun `39 a blank device id is refused, since it would be lost at the next start`() {
        val prepared = PairingState().prepare(START_A).state
        for (id in listOf("", " ")) {
            val refused = prepared.complete(id, T)

            assertEquals("bad_device", refused.error)
            assertNull(refused.start)
            assertEquals(prepared, refused.state)
        }
    }

    // --- Safeguards that no normal path reaches ----------------------------

    @Test
    fun `40 as text, a state shows at most 8 characters of a device id`() {
        val pairedWithB = pair(endedA(), B, START_B, T + 91 * MINUTE)

        for (text in listOf("$pairedWithB", "${endedA()}")) {
            assertFalse(text, text.contains(A) || text.contains(B))
        }
        assertTrue("$pairedWithB".contains(B.take(8)))
        for (text in listOf("$EARLIER_A", "${pairedWithB.earlierDevices}")) {
            assertFalse(text, text.contains(A))
            assertTrue(text, text.contains(A.take(8)))
        }
    }

    @Test
    fun `41 a leftover snapshot cannot turn a paired phone into another device`() {
        val restored = PairingState.restore(
            storedPhase = "paired",
            deviceId = A,
            pairedAtMillis = T,
            pendingStart = START_B,
        )
        assertNull("not read back while paired", restored.pendingStart)

        // Built directly as well, so complete is tested without restore's help.
        for (state in listOf(restored, pairedWithA().copy(pendingStart = START_B))) {
            val refused = state.complete(B, T + 5 * MINUTE)

            assertEquals("no_start", refused.error)
            assertNull(refused.start)
            assertEquals(state, refused.state)
        }
    }
}
