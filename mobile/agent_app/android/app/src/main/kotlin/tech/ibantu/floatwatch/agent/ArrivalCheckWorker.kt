package tech.ibantu.floatwatch.agent

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.util.Log
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.TimeUnit

/**
 * The deleted-message check: are the recorded SMS arrivals in the inbox?
 *
 * [check] runs at the end of every capture run and, through this worker,
 * once more [CHECK_DELAY_S] seconds after the latest arrival, so a message
 * deleted with no SMS after it is still found within minutes. No Flutter
 * engine, and the capture position, totals and last error are never touched.
 *
 * Reads only inbox ids and times, never the body. Logs counts and error
 * codes only.
 */
class ArrivalCheckWorker(context: Context, params: WorkerParameters) :
    Worker(context, params) {

    override fun doWork(): Result {
        check(applicationContext, TRIGGER_DELAYED)
        // No retry by WorkManager: the next SMS run, app start or arrival
        // checks again whatever is still waiting.
        return Result.success()
    }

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
         * runs.
         */
        fun schedule(context: Context) {
            val request = OneTimeWorkRequestBuilder<ArrivalCheckWorker>()
                .setInitialDelay(CHECK_DELAY_S, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                request,
            )
        }

        /**
         * Matches the pending arrivals to the inbox and saves the result.
         * [trigger] is for the log only. [savedThisRun] holds the inbox ids
         * and times of the messages a capture run has read and saved: they
         * count as found even if deleted since, because "deleted before
         * reading" must mean FloatWatch never read them. Never throws; on any
         * failure the arrivals stay pending for the next check.
         */
        fun check(
            context: Context,
            trigger: String,
            savedThisRun: List<ArrivalMatcher.InboxDate> = emptyList(),
        ) {
            val app = context.applicationContext
            if (app.checkSelfPermission(Manifest.permission.READ_SMS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                Log.w(TAG, "arrival check skipped: trigger=$trigger error=${CaptureStore.ERROR_NO_PERMISSION}")
                return
            }
            synchronized(CHECK_LOCK) {
                try {
                    val store = CaptureStore(app)
                    val snapshot = store.arrivalSnapshot()
                    if (snapshot.pending.isEmpty()) return

                    // Taken before the inbox is read, so the inbox is at
                    // least as new as the time arrivals are judged by.
                    val now = System.currentTimeMillis()
                    val from = snapshot.pending.first() - ArrivalMatcher.GRACE_MS
                    // Compared as (id, time) pairs: a reused id with a new
                    // time is a different message.
                    val inbox = (InboxReader(app).datesSince(from) + savedThisRun).distinct()
                    val result = ArrivalMatcher.match(
                        snapshot.pending,
                        inbox,
                        snapshot.recentMatches.toSet(),
                        now,
                    )
                    if (!store.resolveArrivals(result, now)) {
                        Log.w(TAG, "arrival check failed: trigger=$trigger error=${CaptureStore.ERROR_STORE_FAILED}")
                        return
                    }
                    Log.i(
                        TAG,
                        "arrival check: trigger=$trigger matched=${result.matched.size} " +
                            "pending=${result.pending.size} deleted=${result.deleted.size}",
                    )
                } catch (e: SecurityException) {
                    Log.w(TAG, "arrival check failed: trigger=$trigger error=${CaptureStore.ERROR_NO_PERMISSION}")
                } catch (e: Exception) {
                    // The exception is never logged: its text is not ours to trust.
                    Log.w(TAG, "arrival check failed: trigger=$trigger error=${CaptureStore.ERROR_INBOX_READ_FAILED}")
                }
            }
        }
    }
}
