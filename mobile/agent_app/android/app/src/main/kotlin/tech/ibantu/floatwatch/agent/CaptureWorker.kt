package tech.ibantu.floatwatch.agent

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout

/**
 * The capture job. WorkManager runs it in the background, even when the app
 * is closed.
 *
 * It reads new EcoCash messages from the inbox (after the saved position),
 * hands them to Dart in a headless Flutter engine (Dart with no screen), and
 * saves the summary Dart returns. The position moves only after Dart has
 * answered and the save has reached the disk; if anything fails, the same
 * messages are read next time. A save that does not reach the disk is
 * recorded as `store_failed`.
 *
 * Each saved batch also records the inbox ids and times of its rows, in the
 * same write, as proof for the deleted-message check that they were read.
 * At the end of every run that is not stopped, and that has SMS permission,
 * it also runs that check ([ArrivalCheckWorker.check]), which never changes
 * this run's result or status. While a run is in progress, no check judges
 * ([CaptureStore.captureStarted]): the run may hold a message it has read
 * but not yet saved.
 *
 * Logs hold counts, inbox ids, times and error codes only: never message
 * text, senders, references or exception messages.
 */
class CaptureWorker(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {

    private class DartTimeout : Exception()
    private class DartFailed : Exception()

    /** Android's main thread, which the Flutter engine must run on. */
    private val mainThread =
        Executor { Handler(Looper.getMainLooper()).post(it) }.asCoroutineDispatcher()

    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null

    override suspend fun doWork(): Result {
        val trigger = inputData.getString(KEY_TRIGGER) ?: CaptureStore.TRIGGER_APP_START
        val store = CaptureStore(applicationContext)
        val started = System.currentTimeMillis()

        if (applicationContext.checkSelfPermission(Manifest.permission.READ_SMS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return fail(store, trigger, CaptureStore.ERROR_NO_PERMISSION, 0L)
        }

        val reader = InboxReader(applicationContext)
        // Messages this run has received and saved so far, all batches included.
        var received = 0L
        try {
            store.captureStarted()
            var position = store.position()
            if (position == null) {
                // First run: start after the largest id and latest time
                // already in the inbox, so old history is not imported. If
                // the start is not saved, the next run tries again rather
                // than skip ahead. The run then reads on from the start like
                // any other, so a message saved after it (such as the one
                // that woke this job) is not left waiting.
                val start = read { reader.newestPosition() } ?: CaptureStore.Position(0L, 0L)
                if (!store.startFrom(start.dateMillis, start.inboxId)) {
                    return fail(store, trigger, CaptureStore.ERROR_STORE_FAILED, received)
                }
                Log.i(TAG, "first run: start set after inboxId=${start.inboxId}")
                position = start
            }

            // A job woken by an SMS may run before the Messages app has saved
            // the message, so it looks again a few times. This holds even
            // after it has caught up on earlier messages: they may not
            // include the one that woke it.
            var rereadsLeft = if (trigger == CaptureStore.TRIGGER_SMS) REREADS else 0
            var batches = 0
            while (!isStopped) {
                val from = position ?: break
                val rows = read { reader.readAfter(from, BATCH_LIMIT) }
                if (rows.isEmpty()) {
                    if (rereadsLeft > 0) {
                        rereadsLeft--
                        delay(REREAD_DELAY_MS)
                        continue
                    }
                    break
                }

                val summary = runDart(rows)
                // The position moves past every row sent, so Dart must have
                // taken every one; otherwise none is saved and all are read
                // again next time.
                if ((summary["received"] as? Number)?.toLong() != rows.size.toLong()) {
                    throw DartFailed()
                }
                // The marks these rows reach, each on its own: the largest
                // inbox id and the latest time.
                val reached = CaptureStore.Position(
                    dateMillis = rows.maxOf { it.dateMillis },
                    inboxId = rows.maxOf { it.inboxId },
                )
                val runSoFar = received + rows.size
                if (!store.recordSuccess(
                        trigger, summary, System.currentTimeMillis(), runSoFar, reached,
                        savedRows = rows.map { ArrivalMatcher.InboxDate(it.inboxId, it.dateMillis) },
                    )
                ) {
                    // Not saved: stop rather than read the same rows again.
                    return fail(store, trigger, CaptureStore.ERROR_STORE_FAILED, received)
                }
                batches++
                received = runSoFar
                Log.i(
                    TAG,
                    "batch $batches: received=${rows.size} parsed=${summary["parsed"]} " +
                        "unknown=${summary["unknown"]} duplicates=${summary["duplicates"]} " +
                        "maxInboxId=${reached.inboxId}",
                )

                // Neither mark moved: stop, so a batch can never loop.
                val next = store.position()
                if (next == null || next == from) break
                position = next
            }

            if (isStopped) {
                // Android stopped the job. Saved batches stay saved; the
                // status is left as it was, so an earlier error is not
                // replaced by an empty run. The next run carries on.
                Log.i(
                    TAG,
                    "run stopped: trigger=$trigger batches=$batches received=$received",
                )
                return Result.success()
            }

            if (batches == 0 &&
                !store.recordSuccess(
                    trigger, mapOf("received" to 0), System.currentTimeMillis(), received,
                    reached = null,
                )
            ) {
                return fail(store, trigger, CaptureStore.ERROR_STORE_FAILED, received)
            }
            Log.i(
                TAG,
                "run done: trigger=$trigger batches=$batches received=$received " +
                    "ms=${System.currentTimeMillis() - started}",
            )
            store.captureEnded()
            checkArrivals(trigger)
            return Result.success()
        } catch (e: SecurityException) {
            return fail(store, trigger, CaptureStore.ERROR_NO_PERMISSION, received)
        } catch (e: InboxReadFailed) {
            return fail(store, trigger, CaptureStore.ERROR_INBOX_READ_FAILED, received)
        } catch (e: DartTimeout) {
            return fail(store, trigger, CaptureStore.ERROR_DART_TIMEOUT, received)
        } catch (e: DartFailed) {
            return fail(store, trigger, CaptureStore.ERROR_DART_FAILED, received)
        } catch (e: CancellationException) {
            throw e // Android stopped the job; unsaved batches are read again
        } catch (e: Exception) {
            // Anything else (for example the engine failing to start). The
            // exception is never logged: its text could quote a message.
            return fail(store, trigger, CaptureStore.ERROR_DART_FAILED, received)
        } finally {
            store.captureEnded()
            withContext(NonCancellable + mainThread) {
                engine?.destroy()
                engine = null
                channel = null
            }
        }
    }

    /**
     * Records a failed run. Returns success so WorkManager does not retry on
     * its own and does not cancel runs queued behind this one; the next SMS
     * or app start reads the same messages again. If even this status cannot
     * be saved, storage is broken and a retry would not help.
     * [runReceived] is what this run had already saved before failing.
     * The deleted-message check still runs, unless SMS permission is missing,
     * since the inbox may be readable even when Dart or the store failed.
     */
    private fun fail(store: CaptureStore, trigger: String, code: String, runReceived: Long): Result {
        store.captureEnded()
        store.recordFailure(trigger, code, System.currentTimeMillis(), runReceived)
        Log.w(TAG, "run failed: trigger=$trigger error=$code")
        if (code != CaptureStore.ERROR_NO_PERMISSION) checkArrivals(trigger)
        return Result.success()
    }

    /**
     * Runs the deleted-message check. When it leaves something to judge, or
     * fails, it makes sure a delayed check will look again: the receiver may
     * have been stopped before queuing one, and this run is not repeated.
     */
    private fun checkArrivals(trigger: String) {
        if (ArrivalCheckWorker.check(applicationContext, trigger)) {
            try {
                ArrivalCheckWorker.ensureScheduled(applicationContext)
            } catch (e: Exception) {
                // Never logged as text; the next SMS or app start checks again.
                Log.w(TAG, "arrival check not queued: trigger=$trigger")
            }
        }
    }

    private class InboxReadFailed : Exception()

    /** Runs an inbox query; any failure except a missing permission becomes [InboxReadFailed]. */
    private inline fun <T> read(query: () -> T): T =
        try {
            query()
        } catch (e: SecurityException) {
            throw e
        } catch (e: Exception) {
            throw InboxReadFailed()
        }

    /** Sends [rows] to Dart and returns its `CaptureSummary.toMap()`. */
    private suspend fun runDart(rows: List<InboxReader.Row>): Map<*, *> =
        withContext(mainThread) {
            try {
                withTimeout(DART_TIMEOUT_MS) {
                    val channel = channel ?: startEngine()
                    suspendCancellableCoroutine { cont ->
                        val args = mapOf(
                            "test_sender" to SenderRules.testSender,
                            "messages" to rows.map {
                                mapOf(
                                    "inbox_id" to it.inboxId,
                                    "date_millis" to it.dateMillis,
                                    "sender" to it.sender,
                                    "body" to it.body,
                                )
                            },
                        )
                        channel.invokeMethod(
                            METHOD_PROCESS,
                            args,
                            object : MethodChannel.Result {
                                override fun success(result: Any?) {
                                    if (!cont.isActive) return
                                    if (result is Map<*, *>) {
                                        cont.resume(result)
                                    } else {
                                        cont.resumeWithException(DartFailed())
                                    }
                                }

                                // Dart's error text is never read: it could quote a message.
                                override fun error(code: String, message: String?, details: Any?) {
                                    if (cont.isActive) cont.resumeWithException(DartFailed())
                                }

                                override fun notImplemented() {
                                    if (cont.isActive) cont.resumeWithException(DartFailed())
                                }
                            },
                        )
                    }
                }
            } catch (e: TimeoutCancellationException) {
                throw DartTimeout()
            }
        }

    /**
     * Starts the headless engine, runs `captureMain` and waits until Dart
     * says it is ready. Main thread only. One engine serves every batch of
     * this run and is destroyed when the run ends.
     */
    private suspend fun startEngine(): MethodChannel {
        val newEngine = FlutterEngine(applicationContext)
        engine = newEngine
        val newChannel = MethodChannel(newEngine.dartExecutor.binaryMessenger, CHANNEL)
        val ready = CompletableDeferred<Unit>()
        newChannel.setMethodCallHandler { call, result ->
            if (call.method == METHOD_READY) {
                ready.complete(Unit)
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        newEngine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(
                FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                "package:agent/capture_entry.dart",
                "captureMain",
            ),
        )
        ready.await()
        channel = newChannel
        return newChannel
    }

    companion object {
        private const val TAG = "FloatWatchCapture"
        const val WORK_NAME = "ecocash-capture"
        private const val KEY_TRIGGER = "trigger"

        const val CHANNEL = "floatwatch/capture"
        const val METHOD_READY = "ready"
        const val METHOD_PROCESS = "processBatch"

        private const val BATCH_LIMIT = 200
        private const val REREADS = 3
        private const val REREAD_DELAY_MS = 5_000L
        private const val SMS_START_DELAY_S = 3L
        private const val DART_TIMEOUT_MS = 30_000L

        /**
         * Queues a capture run. One unique job: a run asked for while one is
         * going waits and runs afterwards (APPEND_OR_REPLACE). A run woken by
         * an SMS starts after a short wait, so the message is in the inbox.
         */
        fun enqueue(context: Context, trigger: String) {
            val builder = OneTimeWorkRequestBuilder<CaptureWorker>()
                .setInputData(workDataOf(KEY_TRIGGER to trigger))
            if (trigger == CaptureStore.TRIGGER_SMS) {
                builder.setInitialDelay(SMS_START_DELAY_S, TimeUnit.SECONDS)
            }
            WorkManager.getInstance(context).enqueueUniqueWork(
                WORK_NAME,
                ExistingWorkPolicy.APPEND_OR_REPLACE,
                builder.build(),
            )
        }
    }
}
