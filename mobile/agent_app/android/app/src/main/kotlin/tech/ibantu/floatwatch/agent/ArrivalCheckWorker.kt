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
 * later. No Flutter engine, and the capture position, totals and last error
 * are never touched.
 *
 * An arrival is closed only by a row capture has saved (the proof is stored
 * with each batch), never by the inbox alone. A row still in the inbox that
 * capture has not reached keeps its arrival waiting.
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
        fun schedule(context: Context) {
            val request = OneTimeWorkRequestBuilder<ArrivalCheckWorker>()
                .setInitialDelay(CHECK_DELAY_S, TimeUnit.SECONDS)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, CHECK_DELAY_S, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                request,
            )
        }

        /**
         * Judges the pending arrivals and saves the result. [trigger] is for
         * the log only. Returns true when another look is needed: the inbox
         * read or the save failed, or an arrival is still waiting for capture
         * or too young to judge. Returns false when everything is settled, or
         * SMS permission is missing (the next app start handles that). Never
         * throws; on any failure the arrivals stay pending.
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
                    val snapshot = store.arrivalSnapshot()
                    if (snapshot.pending.isEmpty()) return false

                    // Taken before the inbox is read, so the inbox is at
                    // least as new as the time arrivals are judged by.
                    val now = System.currentTimeMillis()
                    val from = snapshot.pending.first() - ArrivalMatcher.GRACE_MS
                    val inbox = InboxReader(app).datesSince(from)

                    // Rows capture has not reached: past either mark of the
                    // saved position, the same rule capture reads by. Before
                    // the first run there is no position, so none is reached.
                    val position = snapshot.position
                    val notYetCaptured = if (position == null) {
                        inbox
                    } else {
                        inbox.filter {
                            it.inboxId > position.inboxId || it.dateMillis > position.dateMillis
                        }
                    }

                    val result = ArrivalMatcher.match(
                        snapshot.pending,
                        snapshot.captured,
                        notYetCaptured,
                        now,
                    )
                    if (!store.resolveArrivals(result, now)) {
                        Log.w(TAG, "arrival check failed: trigger=$trigger error=${CaptureStore.ERROR_STORE_FAILED}")
                        return true
                    }
                    Log.i(
                        TAG,
                        "arrival check: trigger=$trigger matched=${result.matched.size} " +
                            "waiting=${result.waiting.size} pending=${result.pending.size} " +
                            "deleted=${result.deleted.size}",
                    )
                    return result.waiting.isNotEmpty() || result.pending.isNotEmpty()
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
