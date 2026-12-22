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
     * time. Reads only ids and dates, never a body. Null when the inbox holds
     * none; throws [InboxUnavailable] when the inbox cannot be read.
     */
    fun newestPosition(): CaptureStore.Position? {
        val maxId = newestValue(Telephony.Sms._ID) ?: return null
        val maxDate = newestValue(Telephony.Sms.DATE) ?: return null
        return CaptureStore.Position(dateMillis = maxDate, inboxId = maxId)
    }

    /** The largest value of [column] among accepted messages, or null when there are none. */
    private fun newestValue(column: String): Long? {
        val senders = querySenders()
        val cursor = resolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(column),
            senderClause(senders),
            senders.toTypedArray(),
            "$column DESC",
        ) ?: throw InboxUnavailable()
        return cursor.use { if (it.moveToFirst()) it.getLong(0) else null }
    }

    /**
     * Up to [limit] accepted messages not yet processed, in inbox id order.
     * A message is new when its inbox id is larger than [position]'s
     * largest id, or its time is later than [position]'s latest time. Inbox
     * ids only grow, so a phone clock moved back cannot hide a new message;
     * the time covers an id Android reused after a deletion. Reading in id
     * order means a batch cut at [limit] leaves no gap: messages new by time
     * only (id at or below the largest id) come first and are always read
     * in full, and [limit] applies only from the first message new by id.
     * Throws [InboxUnavailable] when the inbox cannot be read.
     */
    fun readAfter(position: CaptureStore.Position, limit: Int = 200): List<Row> {
        val senders = querySenders()
        val selection = "${senderClause(senders)} AND " +
            "(${Telephony.Sms._ID} > ? OR ${Telephony.Sms.DATE} > ?)"
        val args = senders + listOf(
            position.inboxId.toString(),
            position.dateMillis.toString(),
        )

        val rows = ArrayList<Row>()
        val result = resolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(
                Telephony.Sms._ID,
                Telephony.Sms.DATE,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
            ),
            selection,
            args.toTypedArray(),
            "${Telephony.Sms._ID} ASC",
        ) ?: throw InboxUnavailable()
        result.use { cursor ->
            while (cursor.moveToNext()) {
                val newById = cursor.getLong(0) > position.inboxId
                // Cutting among time-only messages could leave some behind
                // the time mark for good, so the limit waits for id-new ones.
                if (rows.size >= limit && newById) break
                rows.add(
                    Row(
                        inboxId = cursor.getLong(0),
                        dateMillis = cursor.getLong(1),
                        sender = cursor.getString(2) ?: "",
                        body = cursor.getString(3) ?: "",
                    ),
                )
            }
        }
        return rows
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
