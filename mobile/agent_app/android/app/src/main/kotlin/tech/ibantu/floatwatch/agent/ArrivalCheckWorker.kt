package tech.ibantu.floatwatch.agent

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.TimeUnit

/**
 * The deleted-message check: has FloatWatch read the message of every
 * recorded SMS arrival?
 *
 * [check] runs at the end of every capture run and, through this worker,
 * [CHECK_DELAY_S] seconds after the latest arrival, so a message deleted with
 * no SMS after it is still found within minutes. While anything is left to
 * judge, or the check failed, this worker asks WorkManager to try again
 * later. It only repeats the check: capture itself runs again only on the
 * next SMS or app start. No Flutter engine, and the capture position, totals
 * and last error are never touched.
 *
 * An arrival is closed only by a row capture has saved (the proof is stored
 * with each batch), never by the inbox alone. A row still in the inbox that
 * capture has not reached keeps its arrival waiting. While a capture run is
 * in progress, the check judges nothing and tries again later.
 *
 * It works only while the phone is paired, and for the device the phone was
 * when the check began. Once the phone is another device, it saves nothing.
 *
 * Reads only inbox ids and times, never the body. Logs counts and error
 * codes only.
 */
class ArrivalCheckWorker(context: Context, params: WorkerParameters) :
    Worker(context, params) {

    override fun doWork(): Result =
        if (check(applicationContext, TRIGGER_DELAYED)) Result.retry() else Result.success()

    companion object {
        private const val TAG = "FloatWatchCapture"
        const val WORK_NAME = "ecocash-arrival-check"
        const val TRIGGER_DELAYED = "delayed"

        /** Comfortably past [ArrivalMatcher.GRACE_MS] after the latest arrival. */
        private const val CHECK_DELAY_S = 150L

        /** One check at a time. The receiver never takes this lock. */
        private val CHECK_LOCK = Any()

        /**
         * Queues the delayed check. REPLACE moves it to [CHECK_DELAY_S] after
         * the latest arrival, so every arrival is old enough to judge when it
         * runs. A retry waits [CHECK_DELAY_S], then longer each time
         * (WorkManager stops growing the wait at 5 hours).
         */
        fun schedule(context: Context) = enqueue(context, ExistingWorkPolicy.REPLACE)

        /**
         * Queues the delayed check only if none is queued, waiting to retry
         * or running (KEEP), so an existing one is never moved. For a capture
         * run whose own check left something to judge: the receiver may have
         * been stopped before it queued one.
         */
        fun ensureScheduled(context: Context) = enqueue(context, ExistingWorkPolicy.KEEP)

        private fun enqueue(context: Context, policy: ExistingWorkPolicy) {
            val request = OneTimeWorkRequestBuilder<ArrivalCheckWorker>()
                .setInitialDelay(CHECK_DELAY_S, TimeUnit.SECONDS)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, CHECK_DELAY_S, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(WORK_NAME, policy, request)
        }

        /**
         * Judges the pending arrivals and saves the result, in three steps:
         * a snapshot (the last arrival id handed out and the time), the inbox
         * read, then the verdicts, worked out and saved in one locked step.
         * Only arrivals recorded before the snapshot are judged, as at its
         * time; arrivals recorded later wait for the next check (see
         * [ArrivalLedger]). [trigger] is for the log only.
         *
         * Returns true when another look is needed: the inbox read or the
         * save failed, or an arrival is still waiting for capture, too young
         * to judge, recorded after the snapshot, or held back because a
         * capture run was in progress (it makes its own check once it has
         * saved). Returns false when everything is settled, when SMS permission
         * is missing (the next app start handles that), when the phone is not
         * paired, or when it became another device meanwhile (whose arrivals
         * schedule their own check). Never throws; on any failure the
         * arrivals stay pending.
         */
        fun check(context: Context, trigger: String): Boolean {
            val app = context.applicationContext
            if (app.checkSelfPermission(Manifest.permission.READ_SMS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                Log.w(TAG, "arrival check skipped: trigger=$trigger error=${CaptureStore.ERROR_NO_PERMISSION}")
                return false
            }
            synchronized(CHECK_LOCK) {
                try {
                    val store = CaptureStore(app)
                    // Step 1, before the inbox is read: which arrivals this
                    // check may judge, and the time it judges them at. Null
                    // while the phone is not paired.
                    val started = store.startCheck() ?: return false
                    val oldest = started.snapshot.oldestMillis ?: return false

                    // Step 2: inbox ids and times only.
                    val inbox = InboxReader(app).datesSince(oldest - ArrivalMatcher.GRACE_MS)

                    // Step 3: verdicts worked out and saved in one locked
                    // step, on the arrivals and proof as they are then.
                    val end = store.judgeArrivals(started, inbox)
                    if (end.result == CaptureStore.SaveResult.NOT_CURRENT) {
                        Log.i(TAG, "arrival check ended, paired again meanwhile: trigger=$trigger")
                        return false
                    }
                    val judged = end.judged
                    if (judged == null) {
                        Log.w(TAG, "arrival check failed: trigger=$trigger error=${CaptureStore.ERROR_STORE_FAILED}")
                        return true
                    }
                    val result = judged.result
                    Log.i(
                        TAG,
                        "arrival check: trigger=$trigger matched=${result.matched.size} " +
                            "waiting=${result.waiting.size} pending=${result.pending.size} " +
                            "deleted=${result.deleted.size} deferred=${judged.deferred}",
                    )
                    return result.waiting.isNotEmpty() || result.pending.isNotEmpty() ||
                        judged.deferred > 0
                } catch (e: SecurityException) {
                    Log.w(TAG, "arrival check failed: trigger=$trigger error=${CaptureStore.ERROR_NO_PERMISSION}")
                    return false
                } catch (e: Exception) {
                    // The exception is never logged: its text is not ours to trust.
                    Log.w(TAG, "arrival check failed: trigger=$trigger error=${CaptureStore.ERROR_INBOX_READ_FAILED}")
                    return true
                }
            }
        }
    }
}
