package tech.ibantu.floatwatch.agent

import android.content.Context
import android.provider.Telephony

/**
 * Reads EcoCash messages (and, in debug builds, the test sender's) from the
 * phone's SMS inbox. The sender filter is part of the query, so messages from
 * anyone else are never read into the app.
 *
 * Errors are thrown to the caller and never logged here: a SecurityException
 * means READ_SMS is not granted.
 */
class InboxReader(context: Context) {

    /**
     * One inbox message, held in memory only until Dart has parsed it.
     * Never log it; [toString] shows the inbox id only.
     */
    class Row(val inboxId: Long, val dateMillis: Long, val sender: String, val body: String) {
        override fun toString(): String = "Row(inboxId=$inboxId)"
    }

    private val resolver = context.applicationContext.contentResolver

    /**
     * The newest accepted message already in the inbox, for the first run.
     * Reads only its id and date, never the body. Null when there is none.
     */
    fun newestPosition(): CaptureStore.Position? {
        val senders = SenderRules.querySenders()
        resolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(Telephony.Sms._ID, Telephony.Sms.DATE),
            senderClause(senders),
            senders.toTypedArray(),
            "${Telephony.Sms.DATE} DESC, ${Telephony.Sms._ID} DESC",
        )?.use { cursor ->
            if (!cursor.moveToFirst()) return null
            return CaptureStore.Position(dateMillis = cursor.getLong(1), inboxId = cursor.getLong(0))
        }
        return null
    }

    /** Up to [limit] accepted messages after [position], oldest first. */
    fun readAfter(position: CaptureStore.Position, limit: Int = 200): List<Row> {
        val senders = SenderRules.querySenders()
        val selection = "${senderClause(senders)} AND " +
            "(${Telephony.Sms.DATE} > ? OR " +
            "(${Telephony.Sms.DATE} = ? AND ${Telephony.Sms._ID} > ?))"
        val args = senders + listOf(
            position.dateMillis.toString(),
            position.dateMillis.toString(),
            position.inboxId.toString(),
        )

        val rows = ArrayList<Row>()
        resolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(
                Telephony.Sms._ID,
                Telephony.Sms.DATE,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
            ),
            selection,
            args.toTypedArray(),
            "${Telephony.Sms.DATE} ASC, ${Telephony.Sms._ID} ASC",
        )?.use { cursor ->
            while (rows.size < limit && cursor.moveToNext()) {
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
     * is not [SenderRules.ECOCASH].
     */
    fun countFromEcocash(): Int =
        resolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            arrayOf(Telephony.Sms._ID),
            "${Telephony.Sms.ADDRESS} = ?",
            arrayOf(SenderRules.ECOCASH),
            null,
        )?.use { it.count } ?: 0

    /** `address IN (?, ?)`: the values are passed as arguments, never in the text. */
    private fun senderClause(senders: List<String>): String =
        "${Telephony.Sms.ADDRESS} IN (${senders.joinToString(", ") { "?" }})"
}
