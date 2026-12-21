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
 * Reads only the sender of each part, never the body, and keeps nothing.
 * When a sender is accepted it queues the capture job, which reads the
 * message from the inbox. Nothing is logged for any other sender, so the log
 * never shows that a personal SMS arrived.
 */
class SmsWakeReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        try {
            val parts = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
            val accepted = parts.any { part -> SenderRules.isAccepted(part?.originatingAddress) }
            if (!accepted) return
            CaptureWorker.enqueue(context, CaptureStore.TRIGGER_SMS)
            Log.i(TAG, "sms: capture queued")
        } catch (e: Exception) {
            // Ignore this SMS rather than crash; the next app start catches up.
            // The exception is never logged: its text could hold message data.
        }
    }

    private companion object {
        const val TAG = "FloatWatchCapture"
    }
}
