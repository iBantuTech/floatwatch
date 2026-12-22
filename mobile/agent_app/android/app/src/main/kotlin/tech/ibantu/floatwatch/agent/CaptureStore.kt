package tech.ibantu.floatwatch.agent

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONObject

/**
 * The inbox position and the capture status, in app-private
 * SharedPreferences (a small key-value file only this app can read).
 *
 * Holds counts, times, a trigger, an error code and the last reference.
 * Never message content. Writes use commit(), so the job reports success
 * only once the values are on disk.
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
     * the last run's count.
     */
    fun recordSuccess(
        trigger: String,
        summary: Map<*, *>,
        now: Long,
        runReceived: Long,
        reached: Position?,
    ): Boolean {
        val received = count(summary["received"])
        val edit = prefs.edit()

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
        return edit.commit()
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

    /** Everything above, for the debug screen. Absent values are null. */
    fun status(): Map<String, Any?> {
        val position = position()
        return mapOf(
            "has_position" to (position != null),
            "position_date_millis" to position?.dateMillis,
            "position_inbox_id" to position?.inboxId,
            "total_received" to prefs.getLong(K_TOTAL_RECEIVED, 0L),
            "total_parsed" to prefs.getLong(K_TOTAL_PARSED, 0L),
            "total_unknown" to prefs.getLong(K_TOTAL_UNKNOWN, 0L),
            "total_duplicates" to prefs.getLong(K_TOTAL_DUPLICATES, 0L),
            "total_by_type" to byTypeTotals(),
            "last_run_at" to longOrNull(K_LAST_RUN_AT),
            "last_run_trigger" to prefs.getString(K_LAST_RUN_TRIGGER, null),
            "last_run_received" to longOrNull(K_LAST_RUN_RECEIVED),
            "last_error" to prefs.getString(K_LAST_ERROR, null),
            "last_reference" to prefs.getString(K_LAST_REFERENCE, null),
            "last_capture_at" to longOrNull(K_LAST_CAPTURE_AT),
        )
    }

    private fun longOrNull(key: String): Long? =
        if (prefs.contains(key)) prefs.getLong(key, 0L) else null

    private fun byTypeTotals(): Map<String, Long> {
        val json = readByType()
        return json.keys().asSequence().associateWith { json.optLong(it, 0L) }
    }

    private fun readByType(): JSONObject =
        try {
            JSONObject(prefs.getString(K_TOTAL_BY_TYPE, null) ?: "{}")
        } catch (e: org.json.JSONException) {
            JSONObject()
        }

    /** Adds this run's counts per type. Only type names (snake_case) are kept. */
    private fun mergedByType(value: Any?): String {
        val totals = readByType()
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

        private val REFERENCE = Regex("""^[A-Z]{2}\d{6}\.\d{4}\.T\d{7}$""")
        private val TYPE_NAME = Regex("""^[a-z_]{1,40}$""")

        /** Dart ints arrive as Int or Long. */
        private fun number(value: Any?): Long? = (value as? Number)?.toLong()

        /** A count from Dart; anything odd or negative counts as 0. */
        private fun count(value: Any?): Long = number(value)?.coerceAtLeast(0L) ?: 0L
    }
}
