package tech.ibantu.floatwatch.agent

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject

/**
 * The pairing, the inbox position and the capture status, in app-private
 * SharedPreferences (a small key-value file only this app can read).
 *
 * Holds device ids, counts, times, a trigger, an error code and the last
 * reference, plus, for the deleted-message check, SMS arrivals (an id and a
 * time each) and the ids and times of inbox messages capture has saved. Never
 * message content or a pairing code. Writes use commit(), so the job reports
 * success only once the values are on disk. The check's bookkeeping is in
 * [ArrivalLedger], the pairing rules in [PairingState], and the names of all
 * values in [StoredKey].
 *
 * Every run and every check works for one device. Each of their saves names
 * it and is compared with the current device under the lock, so work begun
 * before a new pairing can never change the values of the new device.
 */
class CaptureStore(context: Context) {

    /** What became of a save. */
    enum class SaveResult {
        SAVED,

        /** Nothing written: the phone is not, or no longer, that device. */
        NOT_CURRENT,

        /** The write did not reach the disk. */
        DISK_FAILED,
    }

    /** A check that may go on: the device it works for and what it may judge. */
    class CheckStart(val deviceId: String, val snapshot: ArrivalLedger.Snapshot)

    /** The end of a check; [judged] is set only when it was saved. */
    class CheckEnd(val result: SaveResult, val judged: ArrivalLedger.Judged?)

    /**
     * How far capture has read: two high-water marks, kept separately. The
     * largest inbox id processed and the latest inbox time processed (not
     * necessarily from the same message). A message is new when it passes
     * either mark; see [InboxReader.readAfter].
     */
    data class Position(val dateMillis: Long, val inboxId: Long)

    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    /** The saved position, or null before the first pairing. */
    fun position(): Position? {
        if (!prefs.getBoolean(K_POSITION_SET, false)) return null
        return Position(prefs.getLong(K_POSITION_DATE, 0L), prefs.getLong(K_POSITION_ID, 0L))
    }

    // --- Pairing -----------------------------------------------------------

    /** Which device this phone is. Every value comes from one copy of the file. */
    fun pairing(): PairingState = pairingFrom(prefs.all)

    /**
     * Keeps [start], the inbox position from just before the claim. Returns
     * null when it is saved, else an error code.
     */
    fun preparePairing(start: Position): String? = synchronized(ARRIVALS_LOCK) {
        val prepared = pairing().prepare(start)
        if (prepared.error != null) return@synchronized prepared.error
        val edit = prefs.edit()
        writePairing(edit, prepared.state)
        if (edit.commit()) null else ERROR_STORE_FAILED
    }

    /**
     * The claim worked: this phone is now [deviceId]. In one write, so a
     * crash can never leave half a pairing: the pairing, the position capture
     * starts from, and the removal of everything that describes the time
     * before it ([StoredKey.AtPairing]). Returns null when it is saved, else
     * an error code.
     *
     * After a write that failed, Android still has the new values in memory,
     * so a repeat finds the phone paired. The repeat therefore writes too,
     * which on Android 8 and later brings the disk up to date, and answers
     * for the disk. Android 7 skips a write that changes nothing and reports
     * success; there the next save of any other value catches up. The
     * position and totals are not touched by a repeat. See also
     * [savePairingAgain].
     */
    fun completePairing(deviceId: String): String? = synchronized(ARRIVALS_LOCK) {
        val done = pairing().complete(deviceId, System.currentTimeMillis())
        if (done.error != null) return@synchronized done.error
        val edit = prefs.edit()
        val start = done.start
        if (start != null) {
            for (value in StoredKey.entries) {
                if (value.atPairing == StoredKey.AtPairing.CLEARED) edit.remove(value.key)
            }
            edit.putBoolean(K_POSITION_SET, true)
                .putLong(K_POSITION_DATE, start.dateMillis)
                .putLong(K_POSITION_ID, start.inboxId)
        }
        writePairing(edit, done.state)
        pairingUnsaved = !edit.commit()
        if (pairingUnsaved) ERROR_STORE_FAILED else null
    }

    /**
     * Ends [deviceId]. Returns true when this call ended it, false when there
     * was nothing to end (another device by now, or already ended), and null
     * when the write did not reach the disk.
     */
    fun markEnded(deviceId: String, reason: PairingState.EndReason): Boolean? =
        synchronized(ARRIVALS_LOCK) {
            val before = pairing()
            val after = before.end(deviceId, reason, System.currentTimeMillis())
            if (after == before) return@synchronized false
            val edit = prefs.edit()
            writePairing(edit, after)
            pairingUnsaved = !edit.commit()
            if (pairingUnsaved) null else true
        }

    /**
     * Writes the pairing again when the last save of a pairing or of its end
     * did not reach the disk. Until then only this process knows of it. Does
     * nothing otherwise. The values stay as they are, so the first end time
     * and reason are kept. When this fails too, the next call tries again.
     */
    fun savePairingAgain() {
        synchronized(ARRIVALS_LOCK) {
            if (pairingUnsaved) {
                val edit = prefs.edit()
                writePairing(edit, pairing())
                pairingUnsaved = !edit.commit()
            }
        }
    }

    /** Sets or removes every value of the pairing, so no old one is left. */
    private fun writePairing(edit: SharedPreferences.Editor, state: PairingState) {
        fun put(key: String, value: String?) {
            if (value == null) edit.remove(key) else edit.putString(key, value)
        }
        fun put(key: String, value: Long?) {
            if (value == null) edit.remove(key) else edit.putLong(key, value)
        }
        put(K_CAPTURE_STATE, state.phase.stored)
        put(K_DEVICE_ID, state.deviceId)
        put(K_PAIRED_AT, state.pairedAtMillis)
        put(K_ENDED_AT, state.endedAtMillis)
        put(K_END_REASON, state.endReason?.stored)
        put(K_PENDING_START_DATE, state.pendingStart?.dateMillis)
        put(K_PENDING_START_ID, state.pendingStart?.inboxId)
        put(K_EARLIER_DEVICES, earlierJson(state.earlierDevices))
    }

    // --- Capture runs ------------------------------------------------------

    /**
     * Starts a capture run, in one locked step: the run gets the current
     * device and the position to read from, and until [captureEnded] no check
     * judges, since the run may hold a message it has read but not yet saved.
     * That mark is in memory only, so a restarted process starts with no run
     * in progress.
     *
     * While the phone is not paired the run is refused with `not_paired`,
     * which is not stored: it is not a failure. `no_start` is, here, so it
     * cannot land on a newer pairing.
     */
    fun beginRun(trigger: String, now: Long): PairingState.Run = synchronized(ARRIVALS_LOCK) {
        val run = pairing().startRun(position())
        when (run.error) {
            null -> captureRunning = true
            PairingState.ERROR_NO_START -> writeFailure(trigger, PairingState.ERROR_NO_START, now, 0L)
        }
        run
    }

    /**
     * Saves the position and adds [summary] (the map from Dart's
     * `CaptureSummary.toMap()`) to the totals, in one write, so a crash can
     * never save one without the other. [reached] holds the marks of the
     * rows just processed, or null when there were none; each saved mark
     * only moves forward, on its own. [runReceived] is the number of
     * messages received so far in this run, all batches included, shown as
     * the last run's count. [savedRows] are the inbox ids and times of the
     * rows just processed: they join `captured_rows` in the same write, so
     * the deleted-message check can prove they were read even if they are
     * deleted later. Captured rows are dropped only when no arrival still
     * to judge could need them, never to save space.
     *
     * [deviceId] is the device the run started as. A device that has just
     * ended may still save what it read; once the phone is another device,
     * nothing is written.
     */
    fun recordSuccess(
        deviceId: String,
        trigger: String,
        summary: Map<*, *>,
        now: Long,
        runReceived: Long,
        reached: Position?,
        savedRows: List<ArrivalMatcher.InboxDate> = emptyList(),
    ): SaveResult = synchronized(ARRIVALS_LOCK) {
        if (!pairing().maySave(deviceId)) return@synchronized SaveResult.NOT_CURRENT
        val received = count(summary["received"])
        val edit = prefs.edit()

        if (savedRows.isNotEmpty()) {
            val rows = ArrivalLedger.prune(
                (readRows(prefs.getString(K_CAPTURED_ROWS, null)) + savedRows).distinct(),
                readArrivals(prefs.getString(K_PENDING_ARRIVALS, null)),
                now,
            ).sortedBy { it.dateMillis }
            edit.putString(K_CAPTURED_ROWS, rowsJson(rows))
        }

        if (reached != null) {
            val current = position()
            edit.putBoolean(K_POSITION_SET, true)
                .putLong(
                    K_POSITION_DATE,
                    maxOf(reached.dateMillis, current?.dateMillis ?: Long.MIN_VALUE),
                )
                .putLong(
                    K_POSITION_ID,
                    maxOf(reached.inboxId, current?.inboxId ?: Long.MIN_VALUE),
                )
        }

        edit.putLong(K_TOTAL_RECEIVED, prefs.getLong(K_TOTAL_RECEIVED, 0L) + received)
            .putLong(K_TOTAL_PARSED, prefs.getLong(K_TOTAL_PARSED, 0L) + count(summary["parsed"]))
            .putLong(K_TOTAL_UNKNOWN, prefs.getLong(K_TOTAL_UNKNOWN, 0L) + count(summary["unknown"]))
            .putLong(
                K_TOTAL_DUPLICATES,
                prefs.getLong(K_TOTAL_DUPLICATES, 0L) + count(summary["duplicates"]),
            )
            .putString(K_TOTAL_BY_TYPE, mergedByType(summary["by_type"]))
            .putLong(K_LAST_RUN_AT, now)
            .putString(K_LAST_RUN_TRIGGER, trigger)
            .putLong(K_LAST_RUN_RECEIVED, runReceived.coerceAtLeast(0L))
            .remove(K_LAST_ERROR)

        // Kept only when it has the exact shape of a reference, so nothing
        // else from a message can ever be stored here.
        val reference = summary["last_reference"] as? String
        if (reference != null && REFERENCE.matches(reference)) {
            edit.putString(K_LAST_REFERENCE, reference).putLong(K_LAST_CAPTURE_AT, now)
        }
        saved(edit.commit())
    }

    /**
     * A failed run of [deviceId]. The position and totals stay as last saved,
     * so messages not yet saved are read again. [runReceived] is the number
     * of messages this run had already saved before it failed.
     */
    fun recordFailure(
        deviceId: String,
        trigger: String,
        errorCode: String,
        now: Long,
        runReceived: Long,
    ): SaveResult = synchronized(ARRIVALS_LOCK) {
        if (!pairing().maySave(deviceId)) return@synchronized SaveResult.NOT_CURRENT
        saved(writeFailure(trigger, errorCode, now, runReceived))
    }

    /** Only under [ARRIVALS_LOCK], after checking the device. */
    private fun writeFailure(trigger: String, errorCode: String, now: Long, runReceived: Long): Boolean =
        prefs.edit()
            .putLong(K_LAST_RUN_AT, now)
            .putString(K_LAST_RUN_TRIGGER, trigger)
            .putLong(K_LAST_RUN_RECEIVED, runReceived.coerceAtLeast(0L))
            .putString(K_LAST_ERROR, errorCode)
            .commit()

    // --- The deleted-message check -----------------------------------------

    /**
     * Records that an SMS from an accepted sender arrived at [timeMillis],
     * with the next arrival id. Only the id and the time are kept. The list
     * holds at most [ArrivalLedger.MAX_ARRIVALS]; beyond that the oldest are
     * dropped and counted in `arrivals_overflow`. Nothing is recorded while
     * the phone is not paired.
     */
    fun recordArrival(timeMillis: Long): SaveResult = synchronized(ARRIVALS_LOCK) {
        if (!pairing().recordsArrivals) return@synchronized SaveResult.NOT_CURRENT
        if (timeMillis <= 0L) return@synchronized SaveResult.DISK_FAILED
        val recorded = ArrivalLedger.record(
            readArrivals(prefs.getString(K_PENDING_ARRIVALS, null)),
            nextArrivalId(),
            timeMillis,
        )
        val edit = prefs.edit()
            .putString(K_PENDING_ARRIVALS, arrivalsJson(recorded.arrivals))
            .putLong(K_ARRIVAL_SEQ, recorded.nextId)
        if (recorded.dropped > 0) {
            edit.putLong(K_ARRIVALS_OVERFLOW, prefs.getLong(K_ARRIVALS_OVERFLOW, 0L) + recorded.dropped)
        }
        saved(edit.commit())
    }

    /**
     * Step 1 of a check: the last arrival id handed out and the time, read
     * now under the lock. Only arrivals up to that id are judged, as at that
     * time (see [ArrivalLedger]). Null while the phone is not paired: then
     * nothing is judged, and arrivals still waiting when a device ended are
     * cleared by the next pairing.
     */
    fun startCheck(): CheckStart? = synchronized(ARRIVALS_LOCK) {
        val pairing = pairing()
        val deviceId = pairing.deviceId
        if (!pairing.recordsArrivals || deviceId == null) return@synchronized null
        CheckStart(
            deviceId,
            ArrivalLedger.snapshot(
                readArrivals(prefs.getString(K_PENDING_ARRIVALS, null)),
                nextArrivalId(),
                System.currentTimeMillis(),
            ),
        )
    }

    /**
     * Step 3 of a check: judges the arrivals recorded before the snapshot of
     * [check] and saves the verdicts, all in one locked step. [inbox] holds
     * the ids and times of the inbox messages read in step 2.
     *
     * The arrivals, the proof and the position are read here, under the same
     * lock capture saves under, so proof saved after the inbox read still
     * counts, and every verdict applies to exactly the arrival it was made
     * for. When the phone is another device by now, nothing is judged.
     *
     * While a capture run is in progress ([beginRun]), nothing is judged or
     * saved: every arrival is left for the next check, which the capture run
     * itself makes once it has saved its batches.
     */
    fun judgeArrivals(
        check: CheckStart,
        inbox: List<ArrivalMatcher.InboxDate>,
    ): CheckEnd = synchronized(ARRIVALS_LOCK) {
        if (!pairing().maySave(check.deviceId)) {
            return@synchronized CheckEnd(SaveResult.NOT_CURRENT, null)
        }
        val position = position()
        val judged = ArrivalLedger.judge(
            readArrivals(prefs.getString(K_PENDING_ARRIVALS, null)),
            readRows(prefs.getString(K_CAPTURED_ROWS, null)),
            position?.let { ArrivalLedger.Mark(inboxId = it.inboxId, dateMillis = it.dateMillis) },
            inbox,
            check.snapshot,
            captureRunning,
        )
        // Nothing changed, so there is nothing to save.
        if (captureRunning) return@synchronized CheckEnd(SaveResult.SAVED, judged)
        val deleted = judged.result.deleted
        val edit = prefs.edit()
            .putString(K_PENDING_ARRIVALS, arrivalsJson(judged.arrivals))
            .putString(K_CAPTURED_ROWS, rowsJson(judged.captured))
            // Left by an earlier build of this branch; no longer used.
            .remove(K_RECENT_MATCHES)
        if (deleted.isNotEmpty()) {
            edit.putLong(K_DELETED_BEFORE_READ, prefs.getLong(K_DELETED_BEFORE_READ, 0L) + deleted.size)
                .putLong(
                    K_LAST_DELETED_ARRIVAL_AT,
                    maxOf(deleted.max(), prefs.getLong(K_LAST_DELETED_ARRIVAL_AT, Long.MIN_VALUE)),
                )
        }
        if (edit.commit()) CheckEnd(SaveResult.SAVED, judged) else CheckEnd(SaveResult.DISK_FAILED, null)
    }

    /** The capture run has saved what it will save. Safe to call more than once. */
    fun captureEnded() = synchronized(ARRIVALS_LOCK) { captureRunning = false }

    /** The next arrival id to hand out; ids start at 1 (old entries have 0). */
    private fun nextArrivalId(): Long = prefs.getLong(K_ARRIVAL_SEQ, 1L).coerceAtLeast(1L)

    /**
     * Everything above, for the debug screen. Absent values are null. Every
     * value comes from one copy of the file, so the screen never pairs values
     * from two different saves. Arrival times are given as a count only.
     */
    fun status(): Map<String, Any?> {
        val all = prefs.all
        fun long(key: String): Long? = all[key] as? Long
        fun string(key: String): String? = all[key] as? String
        val hasPosition = all[K_POSITION_SET] == true
        val pairing = pairingFrom(all)
        return mapOf(
            "capture_state" to pairing.phase.stored,
            // In full; the screen shows 8 characters of it.
            "device_id" to pairing.deviceId,
            "paired_at" to pairing.pairedAtMillis,
            "ended_at" to pairing.endedAtMillis,
            "has_position" to hasPosition,
            "position_date_millis" to if (hasPosition) long(K_POSITION_DATE) ?: 0L else null,
            "position_inbox_id" to if (hasPosition) long(K_POSITION_ID) ?: 0L else null,
            "total_received" to (long(K_TOTAL_RECEIVED) ?: 0L),
            "total_parsed" to (long(K_TOTAL_PARSED) ?: 0L),
            "total_unknown" to (long(K_TOTAL_UNKNOWN) ?: 0L),
            "total_duplicates" to (long(K_TOTAL_DUPLICATES) ?: 0L),
            "total_by_type" to byTypeTotals(string(K_TOTAL_BY_TYPE)),
            "last_run_at" to long(K_LAST_RUN_AT),
            "last_run_trigger" to string(K_LAST_RUN_TRIGGER),
            "last_run_received" to long(K_LAST_RUN_RECEIVED),
            "last_error" to string(K_LAST_ERROR),
            "last_reference" to string(K_LAST_REFERENCE),
            "last_capture_at" to long(K_LAST_CAPTURE_AT),
            "pending_arrivals" to readArrivals(string(K_PENDING_ARRIVALS)).size.toLong(),
            "deleted_before_read" to (long(K_DELETED_BEFORE_READ) ?: 0L),
            "last_deleted_arrival_at" to long(K_LAST_DELETED_ARRIVAL_AT),
            "arrivals_overflow" to (long(K_ARRIVALS_OVERFLOW) ?: 0L),
        )
    }

    private fun byTypeTotals(stored: String?): Map<String, Long> {
        val json = readByType(stored)
        return json.keys().asSequence().associateWith { json.optLong(it, 0L) }
    }

    private fun readByType(stored: String?): JSONObject =
        try {
            JSONObject(stored ?: "{}")
        } catch (e: org.json.JSONException) {
            JSONObject()
        }

    /** Adds this run's counts per type. Only type names (snake_case) are kept. */
    private fun mergedByType(value: Any?): String {
        val totals = readByType(prefs.getString(K_TOTAL_BY_TYPE, null))
        if (value is Map<*, *>) {
            for ((key, n) in value) {
                if (key !is String || !TYPE_NAME.matches(key)) continue
                totals.put(key, totals.optLong(key, 0L) + count(n))
            }
        }
        return totals.toString()
    }

    companion object {
        const val TRIGGER_APP_START = "app_start"
        const val TRIGGER_SMS = "sms"
        /** The first run after a pairing. */
        const val TRIGGER_PAIRING = "pairing"

        const val ERROR_NO_PERMISSION = "no_permission"
        const val ERROR_INBOX_READ_FAILED = "inbox_read_failed"
        const val ERROR_DART_FAILED = "dart_failed"
        const val ERROR_DART_TIMEOUT = "dart_timeout"
        /** A write to this store did not reach the disk. */
        const val ERROR_STORE_FAILED = "store_failed"

        private const val FILE = "floatwatch_capture"

        // Every name comes from StoredKey, which also says what a new pairing
        // does with the value.
        private val K_CAPTURE_STATE = StoredKey.CAPTURE_STATE.key
        private val K_DEVICE_ID = StoredKey.DEVICE_ID.key
        private val K_PAIRED_AT = StoredKey.PAIRED_AT.key
        private val K_ENDED_AT = StoredKey.ENDED_AT.key
        private val K_END_REASON = StoredKey.END_REASON.key
        private val K_PENDING_START_DATE = StoredKey.PENDING_START_DATE.key
        private val K_PENDING_START_ID = StoredKey.PENDING_START_ID.key
        private val K_EARLIER_DEVICES = StoredKey.EARLIER_DEVICES.key

        private val K_POSITION_SET = StoredKey.POSITION_SET.key
        private val K_POSITION_DATE = StoredKey.POSITION_DATE.key
        private val K_POSITION_ID = StoredKey.POSITION_ID.key
        private val K_TOTAL_RECEIVED = StoredKey.TOTAL_RECEIVED.key
        private val K_TOTAL_PARSED = StoredKey.TOTAL_PARSED.key
        private val K_TOTAL_UNKNOWN = StoredKey.TOTAL_UNKNOWN.key
        private val K_TOTAL_DUPLICATES = StoredKey.TOTAL_DUPLICATES.key
        private val K_TOTAL_BY_TYPE = StoredKey.TOTAL_BY_TYPE.key
        private val K_LAST_RUN_AT = StoredKey.LAST_RUN_AT.key
        private val K_LAST_RUN_TRIGGER = StoredKey.LAST_RUN_TRIGGER.key
        private val K_LAST_RUN_RECEIVED = StoredKey.LAST_RUN_RECEIVED.key
        private val K_LAST_ERROR = StoredKey.LAST_ERROR.key
        private val K_LAST_REFERENCE = StoredKey.LAST_REFERENCE.key
        private val K_LAST_CAPTURE_AT = StoredKey.LAST_CAPTURE_AT.key
        private val K_PENDING_ARRIVALS = StoredKey.PENDING_ARRIVALS.key
        private val K_ARRIVAL_SEQ = StoredKey.ARRIVAL_SEQ.key
        private val K_CAPTURED_ROWS = StoredKey.CAPTURED_ROWS.key
        private val K_RECENT_MATCHES = StoredKey.RECENT_MATCHES.key
        private val K_DELETED_BEFORE_READ = StoredKey.DELETED_BEFORE_READ.key
        private val K_LAST_DELETED_ARRIVAL_AT = StoredKey.LAST_DELETED_ARRIVAL_AT.key
        private val K_ARRIVALS_OVERFLOW = StoredKey.ARRIVALS_OVERFLOW.key

        /**
         * Guards every write to this store, together with the reads it is
         * based on. The receiver, the workers and the screen run in this one
         * app process, so an arrival recorded, a batch saved or a pairing
         * made during another step is never lost or overwritten.
         */
        private val ARRIVALS_LOCK = Any()

        /** Whether a capture run is in progress. Read and changed only under [ARRIVALS_LOCK]. */
        private var captureRunning = false

        /**
         * Whether a pairing or its end is in memory but not on the disk. Here
         * and not in the instance, because every caller makes its own store.
         * Read and changed only under [ARRIVALS_LOCK].
         */
        private var pairingUnsaved = false

        private val REFERENCE = Regex("""^[A-Z]{2}\d{6}\.\d{4}\.T\d{7}$""")
        private val TYPE_NAME = Regex("""^[a-z_]{1,40}$""")

        private fun saved(onDisk: Boolean): SaveResult =
            if (onDisk) SaveResult.SAVED else SaveResult.DISK_FAILED

        /** The pairing in [all], a copy of the stored values. */
        private fun pairingFrom(all: Map<String, *>): PairingState {
            val startDate = all[K_PENDING_START_DATE] as? Long
            val startId = all[K_PENDING_START_ID] as? Long
            return PairingState.restore(
                storedPhase = all[K_CAPTURE_STATE] as? String,
                deviceId = all[K_DEVICE_ID] as? String,
                pairedAtMillis = all[K_PAIRED_AT] as? Long,
                endedAtMillis = all[K_ENDED_AT] as? Long,
                storedEndReason = all[K_END_REASON] as? String,
                // Both numbers or none. A missing one is never taken as 0:
                // that is a real start, and would read the whole inbox.
                pendingStart = if (startDate != null && startId != null) {
                    Position(dateMillis = startDate, inboxId = startId)
                } else {
                    null
                },
                earlierDevices = readEarlier(all[K_EARLIER_DEVICES] as? String),
            )
        }

        /** Stored `[id, paired at, ended at, reason]` entries, oldest first; one without an id is left out. */
        private fun readEarlier(stored: String?): List<PairingState.EarlierDevice> =
            try {
                val json = JSONArray(stored ?: "[]")
                (0 until json.length()).mapNotNull { i ->
                    val entry = json.optJSONArray(i) ?: return@mapNotNull null
                    val id = entry.opt(0) as? String
                    if (id.isNullOrBlank()) return@mapNotNull null
                    PairingState.EarlierDevice(
                        deviceId = id,
                        pairedAtMillis = number(entry.opt(1)),
                        endedAtMillis = number(entry.opt(2)),
                        reason = PairingState.EndReason.entries
                            .firstOrNull { it.stored == entry.opt(3) },
                    )
                }
            } catch (e: org.json.JSONException) {
                emptyList()
            }

        /** Null when there are none, so the value is removed. */
        private fun earlierJson(devices: List<PairingState.EarlierDevice>): String? {
            if (devices.isEmpty()) return null
            val json = JSONArray()
            for (d in devices) {
                json.put(
                    JSONArray()
                        .put(d.deviceId)
                        .put(d.pairedAtMillis ?: JSONObject.NULL)
                        .put(d.endedAtMillis ?: JSONObject.NULL)
                        .put(d.reason?.stored ?: JSONObject.NULL),
                )
            }
            return json.toString()
        }

        /**
         * Stored arrivals, `[id, time]` pairs, oldest first. A bare number is
         * an entry stored before ids existed and gets id 0. Anything damaged,
         * or with a time not above 0, is left out.
         */
        private fun readArrivals(stored: String?): List<ArrivalLedger.Arrival> =
            try {
                val json = JSONArray(stored ?: "[]")
                (0 until json.length()).mapNotNull { i ->
                    val pair = json.optJSONArray(i)
                    val arrival = if (pair != null) {
                        ArrivalLedger.Arrival(pair.optLong(0, -1L), pair.optLong(1, 0L))
                    } else {
                        ArrivalLedger.Arrival(0L, json.optLong(i, 0L))
                    }
                    arrival.takeIf { it.id >= 0L && it.timeMillis > 0L }
                }.sortedWith(compareBy({ it.timeMillis }, { it.id }))
            } catch (e: org.json.JSONException) {
                emptyList()
            }

        private fun arrivalsJson(arrivals: List<ArrivalLedger.Arrival>): String {
            val json = JSONArray()
            for (a in arrivals) json.put(JSONArray().put(a.id).put(a.timeMillis))
            return json.toString()
        }

        /** Stored `[inbox id, inbox time]` pairs; anything damaged or not above 0 is left out. */
        private fun readRows(stored: String?): List<ArrivalMatcher.InboxDate> =
            try {
                val json = JSONArray(stored ?: "[]")
                (0 until json.length()).mapNotNull { i ->
                    val pair = json.optJSONArray(i) ?: return@mapNotNull null
                    val id = pair.optLong(0, 0L)
                    val date = pair.optLong(1, 0L)
                    if (id > 0L && date > 0L) ArrivalMatcher.InboxDate(id, date) else null
                }
            } catch (e: org.json.JSONException) {
                emptyList()
            }

        private fun rowsJson(rows: List<ArrivalMatcher.InboxDate>): String {
            val json = JSONArray()
            for (r in rows) json.put(JSONArray().put(r.inboxId).put(r.dateMillis))
            return json.toString()
        }

        /** Dart ints arrive as Int or Long. */
        private fun number(value: Any?): Long? = (value as? Number)?.toLong()

        /** A count from Dart; anything odd or negative counts as 0. */
        private fun count(value: Any?): Long = number(value)?.coerceAtLeast(0L) ?: 0L
    }
}
