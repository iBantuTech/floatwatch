package tech.ibantu.floatwatch.agent

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import android.util.Log

/**
 * Wakes the app when an SMS arrives, even when the app is closed (but not
 * after a force-stop, which Android respects until the app is opened again).
 *
 * Reads only the sender of each part, never the body. When a sender is
 * accepted it queues the capture job, which reads the message from the
 * inbox, and keeps one thing: the arrival time, for the deleted-message
 * check (see [ArrivalCheckWorker]). One broadcast is one message, however
 * many parts it has, so one arrival is recorded per broadcast. Nothing is
 * logged or kept for any other sender, so the log never shows that a
 * personal SMS arrived.
 */
class SmsWakeReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        // Read first, so the arrival time is as close to the arrival as possible.
        val arrivedAt = System.currentTimeMillis()
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        try {
            val parts = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
            val accepted = parts.any { part -> SenderRules.isAccepted(part?.originatingAddress) }
            if (!accepted) return
            // Capture first, so a storage problem below can never stop it.
            CaptureWorker.enqueue(context, CaptureStore.TRIGGER_SMS)
            val recorded = CaptureStore(context).recordArrival(arrivedAt)
            ArrivalCheckWorker.schedule(context)
            if (recorded) {
                Log.i(TAG, "sms: capture queued")
            } else {
                Log.w(TAG, "sms: capture queued, arrival not saved error=${CaptureStore.ERROR_STORE_FAILED}")
            }
        } catch (e: Exception) {
            // Ignore this SMS rather than crash; the next app start catches up.
            // The exception is never logged: its text could hold message data.
        }
    }

    private companion object {
        const val TAG = "FloatWatchCapture"
    }
}
