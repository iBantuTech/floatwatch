package tech.ibantu.floatwatch.agent

import android.content.Context
import android.provider.Telephony

/**
 * Reads EcoCash messages (and, in debug builds, the test sender's) from the
 * phone's SMS inbox. The sender filter is part of the query, so messages from
 * anyone else are never read into the app.
 *
 * Senders are compared trimmed and in capitals, the same rule as
 * [SenderRules.isAccepted], so the receiver and the query never disagree.
 *
 * Errors are thrown to the caller and never logged here: a SecurityException
 * means READ_SMS is not granted, and [InboxUnavailable] means the inbox gave
 * no answer (which is never taken to mean "no messages").
 */
class InboxReader(context: Context) {

    /**
     * One inbox message, held in memory only until Dart has parsed it.
     * Never log it; [toString] shows the inbox id only.
     */
    class Row(val inboxId: Long, val dateMillis: Long, val sender: String, val body: String) {
        override fun toString(): String = "Row(inboxId=$inboxId)"
    }

    /** The inbox gave no answer (no cursor). Carries no message text. */
    class InboxUnavailable : Exception()

    private val resolver = context.applicationContext.contentResolver

    /**
     * The high-water marks of the accepted messages already in the inbox,
     * for the first run: the largest inbox id and, separately, the latest
     * time. Both come from one query, so they describe the same moment: a
     * message arriving meanwhile is either wholly in the start or wholly
     * after it. Reads only ids and dates, never a body. Null when the inbox
     * holds none; throws [InboxUnavailable] when the inbox cannot be read.
     */
    fun newestPosition(): CaptureStore.Position? {
        val senders = querySenders()
        val cursor = resolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(Telephony.Sms._ID, Telephony.Sms.DATE),
            senderClause(senders),
            senders.toTypedArray(),
            null,
        ) ?: throw InboxUnavailable()
        var found = false
        var maxId = Long.MIN_VALUE
        var maxDate = Long.MIN_VALUE
        cursor.use {
            while (it.moveToNext()) {
                found = true
                maxId = maxOf(maxId, it.getLong(0))
                maxDate = maxOf(maxDate, it.getLong(1))
            }
        }
        if (!found) return null
        return CaptureStore.Position(dateMillis = maxDate, inboxId = maxId)
    }

    /**
     * About [limit] accepted messages not yet processed. A message is new
     * when its inbox id is larger than [position]'s largest id, or its time
     * is later than [position]'s latest time. Inbox ids only grow, so a
     * phone clock moved back cannot hide a new message; the time covers an
     * id Android reused after a deletion.
     *
     * A batch holds one kind only, so a cut at [limit] never leaves a gap:
     * - Messages new by time only (id at or below the largest id) come
     *   first, in time order. Everything left behind is later than the last
     *   one read, so the time mark cannot pass it. The cut waits until the
     *   time changes, so no message is left level with the mark.
     * - Only when none are left, messages new by id, in id order. Everything
     *   left behind has a larger id, so the id mark cannot pass it.
     *
     * The id query runs first and the time-only query second. Android gives
     * each new message the next id after the largest, and messages appear
     * in the order they are saved, so a reused-id message saved before the
     * second query is found by it, and one saved after it has an id larger
     * than every message already read, so the id mark catches it. (Asked
     * the other way round, a reused-id message saved between the queries
     * could be passed by the time mark and never read.)
     *
     * Throws [InboxUnavailable] when the inbox cannot be read.
     */
    fun readAfter(position: CaptureStore.Position, limit: Int = 200): List<Row> {
        val idNew = readRows(
            "${Telephony.Sms._ID} > ?",
            listOf(position.inboxId.toString()),
            "${Telephony.Sms._ID} ASC",
            limit,
            cutAtNewTimeOnly = false,
        )
        val timeOnly = readRows(
            "${Telephony.Sms._ID} <= ? AND ${Telephony.Sms.DATE} > ?",
            listOf(position.inboxId.toString(), position.dateMillis.toString()),
            "${Telephony.Sms.DATE} ASC, ${Telephony.Sms._ID} ASC",
            limit,
            cutAtNewTimeOnly = true,
        )
        return if (timeOnly.isNotEmpty()) timeOnly else idNew
    }

    /**
     * Accepted messages matching [condition], in [order], up to [limit].
     * With [cutAtNewTimeOnly], reading goes past [limit] until the time
     * changes, so messages sharing the last time are never split.
     */
    private fun readRows(
        condition: String,
        conditionArgs: List<String>,
        order: String,
        limit: Int,
        cutAtNewTimeOnly: Boolean,
    ): List<Row> {
        val senders = querySenders()
        val rows = ArrayList<Row>()
        val result = resolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(
                Telephony.Sms._ID,
                Telephony.Sms.DATE,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
            ),
            "${senderClause(senders)} AND ($condition)",
            (senders + conditionArgs).toTypedArray(),
            order,
        ) ?: throw InboxUnavailable()
        result.use { cursor ->
            while (cursor.moveToNext()) {
                val dateMillis = cursor.getLong(1)
                if (rows.size >= limit &&
                    (!cutAtNewTimeOnly || dateMillis != rows.last().dateMillis)
                ) {
                    break
                }
                rows.add(
                    Row(
                        inboxId = cursor.getLong(0),
                        dateMillis = dateMillis,
                        sender = cursor.getString(2) ?: "",
                        body = cursor.getString(3) ?: "",
                    ),
                )
            }
        }
        return rows
    }

    /**
     * The id and time of every accepted message whose inbox time is at or
     * after [fromMillis], for the deleted-message check. Reads only `_id` and
     * `date`, never the address or the body. No limit: the window starts
     * shortly before the oldest arrival still waiting to be judged, and a row
     * is two numbers. Throws [InboxUnavailable] when the inbox cannot be read,
     * never an empty list in its place.
     */
    fun datesSince(fromMillis: Long): List<ArrivalMatcher.InboxDate> {
        val senders = querySenders()
        val cursor = resolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(Telephony.Sms._ID, Telephony.Sms.DATE),
            "${senderClause(senders)} AND ${Telephony.Sms.DATE} >= ?",
            (senders + fromMillis.toString()).toTypedArray(),
            null,
        ) ?: throw InboxUnavailable()
        val dates = ArrayList<ArrivalMatcher.InboxDate>()
        cursor.use {
            while (it.moveToNext()) {
                dates.add(ArrivalMatcher.InboxDate(inboxId = it.getLong(0), dateMillis = it.getLong(1)))
            }
        }
        return dates
    }

    /**
     * How many inbox messages are stored with exactly the EcoCash address
     * (test sender excluded). Reads only `_id`. For the debug screen: 0 while
     * EcoCash messages are visible on the phone means EcoCash's stored address
     * is not [SenderRules.ECOCASH]. The exact match is on purpose: this
     * count shows how the phone stores the address. Throws
     * [InboxUnavailable] when the inbox cannot be read, never a false 0.
     */
    fun countFromEcocash(): Int =
        (
            resolver.query(
                Telephony.Sms.Inbox.CONTENT_URI,
                arrayOf(Telephony.Sms._ID),
                "${Telephony.Sms.ADDRESS} = ?",
                arrayOf(SenderRules.ECOCASH),
                null,
            ) ?: throw InboxUnavailable()
        ).use { it.count }

    /** The accepted senders, trimmed and in capitals, to match [senderClause]. */
    private fun querySenders(): List<String> =
        SenderRules.querySenders().map { it.trim().uppercase() }

    /**
     * `UPPER(TRIM(address)) IN (?, ?)`: the stored address is compared trimmed
     * and in capitals. The values are passed as arguments, never in the text.
     */
    private fun senderClause(senders: List<String>): String =
        "UPPER(TRIM(${Telephony.Sms.ADDRESS})) IN (${senders.joinToString(", ") { "?" }})"
}
