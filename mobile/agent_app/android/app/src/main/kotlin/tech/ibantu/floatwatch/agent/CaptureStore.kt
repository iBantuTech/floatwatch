package tech.ibantu.floatwatch.agent

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject

/**
 * The inbox position and the capture status, in app-private
 * SharedPreferences (a small key-value file only this app can read).
 *
 * Holds counts, times, a trigger, an error code and the last reference,
 * plus, for the deleted-message check, SMS arrival times and the ids and
 * times of inbox messages capture has saved. Never message content. Writes
 * use commit(), so the job reports success only once the values are on disk.
 */
class CaptureStore(context: Context) {

    /**
     * How far capture has read: two high-water marks, kept separately. The
     * largest inbox id processed and the latest inbox time processed (not
     * necessarily from the same message). A message is new when it passes
     * either mark; see [InboxReader.readAfter].
     */
    data class Position(val dateMillis: Long, val inboxId: Long)

    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    /** The saved position, or null before the first run. */
    fun position(): Position? {
        if (!prefs.getBoolean(K_POSITION_SET, false)) return null
        return Position(prefs.getLong(K_POSITION_DATE, 0L), prefs.getLong(K_POSITION_ID, 0L))
    }

    /** First run: start after the newest message already in the inbox. */
    fun startFrom(dateMillis: Long, inboxId: Long): Boolean =
        prefs.edit()
            .putBoolean(K_POSITION_SET, true)
            .putLong(K_POSITION_DATE, dateMillis)
            .putLong(K_POSITION_ID, inboxId)
            .commit()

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
     * deleted later.
     */
    fun recordSuccess(
        trigger: String,
        summary: Map<*, *>,
        now: Long,
        runReceived: Long,
        reached: Position?,
        savedRows: List<ArrivalMatcher.InboxDate> = emptyList(),
    ): Boolean = synchronized(ARRIVALS_LOCK) {
        val received = count(summary["received"])
        val edit = prefs.edit()

        if (savedRows.isNotEmpty()) {
            val rows = (readRows(prefs.getString(K_CAPTURED_ROWS, null)) + savedRows)
                .distinct()
                .sortedBy { it.dateMillis }
                .takeLast(MAX_CAPTURED_ROWS)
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
        edit.commit()
    }

    /**
     * A failed run. The position and totals stay as last saved, so messages
     * not yet saved are read again. [runReceived] is the number of messages
     * this run had already saved before it failed.
     */
    fun recordFailure(trigger: String, errorCode: String, now: Long, runReceived: Long): Boolean =
        prefs.edit()
            .putLong(K_LAST_RUN_AT, now)
            .putString(K_LAST_RUN_TRIGGER, trigger)
            .putLong(K_LAST_RUN_RECEIVED, runReceived.coerceAtLeast(0L))
            .putString(K_LAST_ERROR, errorCode)
            .commit()

    /**
     * What the check needs, read together: the arrivals still to judge, the
     * rows capture has saved and not yet used to close an arrival, and the
     * capture position (null before the first run).
     */
    data class ArrivalSnapshot(
        val pending: List<Long>,
        val captured: List<ArrivalMatcher.InboxDate>,
        val position: Position?,
    )

    /**
     * Records that an SMS from an accepted sender arrived at [timeMillis].
     * Only the time is kept. The list holds at most [MAX_PENDING_ARRIVALS];
     * beyond that the oldest are dropped and counted in `arrivals_overflow`.
     */
    fun recordArrival(timeMillis: Long): Boolean = synchronized(ARRIVALS_LOCK) {
        if (timeMillis <= 0L) return@synchronized false
        val times = (readTimes(prefs.getString(K_PENDING_ARRIVALS, null)) + timeMillis).sorted()
        val dropped = (times.size - MAX_PENDING_ARRIVALS).coerceAtLeast(0)
        val edit = prefs.edit().putString(K_PENDING_ARRIVALS, timesJson(times.drop(dropped)))
        if (dropped > 0) {
            edit.putLong(K_ARRIVALS_OVERFLOW, prefs.getLong(K_ARRIVALS_OVERFLOW, 0L) + dropped)
        }
        edit.commit()
    }

    /** What the check needs, from one consistent state. */
    fun arrivalSnapshot(): ArrivalSnapshot = synchronized(ARRIVALS_LOCK) {
        ArrivalSnapshot(
            pending = readTimes(prefs.getString(K_PENDING_ARRIVALS, null)),
            captured = readRows(prefs.getString(K_CAPTURED_ROWS, null)),
            position = position(),
        )
    }

    /**
     * Saves a check's [result], judged at [now], in one write.
     *
     * Removes from the current list only the arrivals the check closed or
     * judged deleted (one copy each), so an arrival recorded during the check
     * stays, and waiting and pending arrivals stay. A deletion is counted
     * only for an arrival actually removed here, so the same arrival is never
     * counted twice. Each captured row that closed an arrival is used up, so
     * it can never close another. Captured rows too old to close any arrival
     * still to be judged are dropped.
     */
    fun resolveArrivals(result: ArrivalMatcher.Result, now: Long): Boolean =
        synchronized(ARRIVALS_LOCK) {
            val remaining = readTimes(prefs.getString(K_PENDING_ARRIVALS, null)).toMutableList()
            val captured = readRows(prefs.getString(K_CAPTURED_ROWS, null)).toMutableList()
            for (match in result.matched) {
                remaining.remove(match.arrivalMillis)
                captured.remove(match.captured)
            }

            var deletedNow = 0L
            var latestDeleted = Long.MIN_VALUE
            for (arrival in result.deleted) {
                if (remaining.remove(arrival)) {
                    deletedNow++
                    latestDeleted = maxOf(latestDeleted, arrival)
                }
            }

            // A row older than this cannot be within the window of any
            // arrival still to judge, nor of one recorded from now on.
            val floor = minOf(remaining.minOrNull() ?: now, now) - ArrivalMatcher.GRACE_MS
            val keptCaptured = captured.filter { it.dateMillis >= floor }

            val edit = prefs.edit()
                .putString(K_PENDING_ARRIVALS, timesJson(remaining))
                .putString(K_CAPTURED_ROWS, rowsJson(keptCaptured))
                // Left by an earlier build of this branch; no longer used.
                .remove(K_RECENT_MATCHES)
            if (deletedNow > 0) {
                edit.putLong(K_DELETED_BEFORE_READ, prefs.getLong(K_DELETED_BEFORE_READ, 0L) + deletedNow)
                    .putLong(
                        K_LAST_DELETED_ARRIVAL_AT,
                        maxOf(latestDeleted, prefs.getLong(K_LAST_DELETED_ARRIVAL_AT, Long.MIN_VALUE)),
                    )
            }
            edit.commit()
        }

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
        return mapOf(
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
            "pending_arrivals" to readTimes(string(K_PENDING_ARRIVALS)).size.toLong(),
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

        const val ERROR_NO_PERMISSION = "no_permission"
        const val ERROR_INBOX_READ_FAILED = "inbox_read_failed"
        const val ERROR_DART_FAILED = "dart_failed"
        const val ERROR_DART_TIMEOUT = "dart_timeout"
        /** A write to this store did not reach the disk. */
        const val ERROR_STORE_FAILED = "store_failed"

        private const val FILE = "floatwatch_capture"

        private const val K_POSITION_SET = "position_set"
        private const val K_POSITION_DATE = "position_date_millis"
        private const val K_POSITION_ID = "position_inbox_id"
        private const val K_TOTAL_RECEIVED = "total_received"
        private const val K_TOTAL_PARSED = "total_parsed"
        private const val K_TOTAL_UNKNOWN = "total_unknown"
        private const val K_TOTAL_DUPLICATES = "total_duplicates"
        private const val K_TOTAL_BY_TYPE = "total_by_type"
        private const val K_LAST_RUN_AT = "last_run_at"
        private const val K_LAST_RUN_TRIGGER = "last_run_trigger"
        private const val K_LAST_RUN_RECEIVED = "last_run_received"
        private const val K_LAST_ERROR = "last_error"
        private const val K_LAST_REFERENCE = "last_reference"
        private const val K_LAST_CAPTURE_AT = "last_capture_at"
        private const val K_PENDING_ARRIVALS = "pending_arrivals"
        private const val K_CAPTURED_ROWS = "captured_rows"
        private const val K_RECENT_MATCHES = "recent_matches"
        private const val K_DELETED_BEFORE_READ = "deleted_before_read"
        private const val K_LAST_DELETED_ARRIVAL_AT = "last_deleted_arrival_at"
        private const val K_ARRIVALS_OVERFLOW = "arrivals_overflow"

        const val MAX_PENDING_ARRIVALS = 500
        const val MAX_CAPTURED_ROWS = 500

        /**
         * Guards every read-change-write of the arrival values and the
         * captured rows. The receiver and the workers run in this one app
         * process, so this lock keeps an arrival recorded, or a batch saved,
         * during a check from being lost.
         */
        private val ARRIVALS_LOCK = Any()

        private val REFERENCE = Regex("""^[A-Z]{2}\d{6}\.\d{4}\.T\d{7}$""")
        private val TYPE_NAME = Regex("""^[a-z_]{1,40}$""")

        /** Stored arrival times, oldest first; anything damaged or not above 0 is left out. */
        private fun readTimes(stored: String?): List<Long> =
            try {
                val json = JSONArray(stored ?: "[]")
                (0 until json.length()).map { json.optLong(it, 0L) }.filter { it > 0L }.sorted()
            } catch (e: org.json.JSONException) {
                emptyList()
            }

        private fun timesJson(times: List<Long>): String = JSONArray(times).toString()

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
