package tech.ibantu.floatwatch.agent

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import androidx.work.WorkManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The app's screen. Also answers the debug screen on `floatwatch/status`:
 * the capture status, the SMS permission request, and the catch-up run when
 * the app opens. Active only while the app is open.
 *
 * On `floatwatch/pairing` it does the phone's part of a pairing. Dart talks
 * to the server and never hands over the pairing code; what is kept on the
 * phone is saved here, through [CaptureStore].
 *
 * While the screen is visible it also tells Dart `statusChanged` whenever
 * the capture job or the deleted-message check changes state, so the debug
 * screen refreshes without a timer.
 */
class MainActivity : FlutterActivity() {

    /** The debug screen's permission request, answered when Android replies. */
    private var pendingPermission: MethodChannel.Result? = null

    /** The status channel, while the Flutter engine is attached. */
    private var statusChannel: MethodChannel? = null

    /** The pairing channel, while the Flutter engine is attached. */
    private var pairingChannel: MethodChannel? = null

    /** A pairing call that did not work. Carries a code only, never a text. */
    private class PairingCallFailed(val code: String) : Exception()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        watchJobs()
    }

    /**
     * Watches both background jobs. Tied to this screen's lifecycle: Android
     * delivers changes only while it is visible, delivers the latest state
     * again when it comes back to the front, and stops watching when it is
     * destroyed. Nothing runs for this while the app is not on screen.
     */
    private fun watchJobs() {
        val workManager = WorkManager.getInstance(applicationContext)
        for (name in listOf(CaptureWorker.WORK_NAME, ArrivalCheckWorker.WORK_NAME)) {
            workManager.getWorkInfosForUniqueWorkLiveData(name).observe(this) {
                statusChannel?.invokeMethod(METHOD_STATUS_CHANGED, null)
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        statusChannel?.setMethodCallHandler(null)
        statusChannel = null
        pairingChannel?.setMethodCallHandler(null)
        pairingChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STATUS_CHANNEL)
        statusChannel = channel
        channel
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getStatus" -> result.success(status())
                    "requestSmsPermission" -> requestSmsPermission(result)
                    "enqueueCapture" -> {
                        CaptureWorker.enqueue(applicationContext, CaptureStore.TRIGGER_APP_START)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        pairingChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PAIRING_CHANNEL)
            .also { it.setMethodCallHandler(::onPairingCall) }
    }

    /**
     * Answers one call on the pairing channel. Every error is caught here and
     * sent as a code: left alone, Flutter would log its text and pass it on.
     */
    private fun onPairingCall(call: MethodCall, result: MethodChannel.Result) {
        val answer: Any?
        try {
            answer = pairingAnswer(call)
        } catch (e: PairingCallFailed) {
            result.error(e.code, null, null)
            return
        } catch (e: Exception) {
            result.error(ERROR_UNAVAILABLE, null, null)
            return
        }
        result.success(answer)
    }

    private fun pairingAnswer(call: MethodCall): Any? = when (call.method) {
        "getPairing" -> pairingStatus()
        "getPhoneDetails" -> phoneDetails()
        "readStart" -> readStart()
        "preparePairing" -> preparePairing(call)
        "completePairing" -> completePairing(call)
        "markEnded" -> markEnded(call)
        "openAppSettings" -> openAppSettings()
        else -> throw PairingCallFailed(ERROR_UNAVAILABLE)
    }

    /**
     * The saved state. Every check and every tap on "Pair" begins with this
     * call, so an earlier save that failed is tried again here.
     */
    private fun pairingStatus(): Map<String, Any?> {
        val store = CaptureStore(this)
        store.savePairingAgain()
        val pairing = store.pairing()
        return mapOf(
            "capture_state" to pairing.phase.stored,
            "device_id" to pairing.deviceId,
            "end_reason" to pairing.endReason?.stored,
            "has_pending_start" to (pairing.pendingStart != null),
            "sms_permission" to hasSmsPermission(),
        )
    }

    /** What the owner sees about this phone; sent with the claim. */
    private fun phoneDetails(): Map<String, Any?> {
        val maker = Build.MANUFACTURER.orEmpty()
        val model = Build.MODEL.orEmpty()
        return mapOf(
            "model" to if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model",
            "android_version" to Build.VERSION.RELEASE.orEmpty(),
            "app_version" to packageManager.getPackageInfo(packageName, 0).versionName.orEmpty(),
        )
    }

    /**
     * The inbox position now; saves nothing. An inbox with no EcoCash message
     * gives 0 and 0, so capture starts with the first one. An inbox that
     * cannot be read is an error and never 0 and 0, which would import every
     * old message.
     */
    private fun readStart(): Map<String, Any?> {
        if (!hasSmsPermission()) throw PairingCallFailed(CaptureStore.ERROR_NO_PERMISSION)
        val start = try {
            InboxReader(this).newestPosition() ?: CaptureStore.Position(dateMillis = 0L, inboxId = 0L)
        } catch (e: SecurityException) {
            throw PairingCallFailed(CaptureStore.ERROR_NO_PERMISSION)
        } catch (e: Exception) {
            throw PairingCallFailed(CaptureStore.ERROR_INBOX_READ_FAILED)
        }
        return mapOf("inbox_id" to start.inboxId, "date_millis" to start.dateMillis)
    }

    private fun preparePairing(call: MethodCall): Any? {
        val start = CaptureStore.Position(
            dateMillis = positionNumber(call, "date_millis"),
            inboxId = positionNumber(call, "inbox_id"),
        )
        CaptureStore(this).preparePairing(start)?.let { throw PairingCallFailed(it) }
        return null
    }

    /**
     * Saves the pairing, then queues the run that reads on from the start. A
     * run that cannot be queued is not an error: the phone is paired, and the
     * next SMS or app start reads the same messages.
     *
     * When the save did not reach the disk, the run is queued all the same:
     * in memory the phone is paired, so the next tap on "Pair" would not come
     * here again, and the run's own save writes the pairing too.
     */
    private fun completePairing(call: MethodCall): Any? {
        val deviceId = deviceId(call)
        val error = CaptureStore(this).completePairing(deviceId)
        if (error == null) {
            Log.i(TAG, "paired: device=${PairingState.shortId(deviceId)}")
            queuePairingRun()
            return null
        }
        if (error == CaptureStore.ERROR_STORE_FAILED) {
            Log.w(TAG, "paired, not saved: error=$error")
            queuePairingRun()
        }
        throw PairingCallFailed(error)
    }

    /** Never throws, so it cannot change the answer to Dart. */
    private fun queuePairingRun() {
        try {
            CaptureWorker.enqueue(applicationContext, CaptureStore.TRIGGER_PAIRING)
        } catch (e: Exception) {
            Log.w(TAG, "paired, capture not queued")
        }
    }

    /** Answers whether this call ended the device. */
    private fun markEnded(call: MethodCall): Boolean {
        val deviceId = deviceId(call)
        val name = call.argument<Any>("reason")
        val reason = PairingState.EndReason.entries.firstOrNull { it.stored == name }
            ?: throw PairingCallFailed(ERROR_BAD_REQUEST)
        val ended = CaptureStore(this).markEnded(deviceId, reason)
            ?: throw PairingCallFailed(CaptureStore.ERROR_STORE_FAILED)
        if (ended) {
            Log.i(TAG, "ended: device=${PairingState.shortId(deviceId)} reason=${reason.stored}")
        }
        return ended
    }

    private fun openAppSettings(): Any? {
        startActivity(
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", packageName, null),
            ),
        )
        return null
    }

    private fun deviceId(call: MethodCall): String =
        call.argument<Any>("device_id") as? String ?: throw PairingCallFailed(ERROR_BAD_REQUEST)

    /**
     * A whole number from Dart, which arrives as Int or Long. A missing, odd
     * or negative one is refused and never read as 0, which is a real start.
     */
    private fun positionNumber(call: MethodCall, name: String): Long {
        val number = when (val value = call.argument<Any>(name)) {
            is Int -> value.toLong()
            is Long -> value
            else -> null
        }
        if (number == null || number < 0L) throw PairingCallFailed(ERROR_BAD_REQUEST)
        return number
    }

    /** The stored status plus what only the app can tell. No message content. */
    private fun status(): Map<String, Any?> {
        val granted = hasSmsPermission()
        val ecocashInInbox =
            if (!granted) {
                null
            } else {
                try {
                    InboxReader(this).countFromEcocash()
                } catch (e: Exception) {
                    null
                }
            }
        return CaptureStore(this).status() + mapOf(
            "sms_permission" to granted,
            "ecocash_in_inbox" to ecocashInInbox,
            // Whether a test sender is built in; never the number.
            "test_sender_set" to SenderRules.testSender.isNotEmpty(),
        )
    }

    private fun hasSmsPermission(): Boolean =
        SMS_PERMISSIONS.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    private fun requestSmsPermission(result: MethodChannel.Result) {
        if (hasSmsPermission()) {
            result.success(true)
            return
        }
        pendingPermission?.success(false) // an earlier request is superseded
        pendingPermission = result
        requestPermissions(SMS_PERMISSIONS, REQUEST_SMS)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_SMS) return
        val granted = grantResults.isNotEmpty() &&
            grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        if (granted) {
            // A paired phone catches up on what arrived without permission.
            // On a phone that is not paired the run ends at once.
            CaptureWorker.enqueue(applicationContext, CaptureStore.TRIGGER_APP_START)
        }
        pendingPermission?.success(granted)
        pendingPermission = null
    }

    private companion object {
        const val TAG = "FloatWatchCapture"

        const val PAIRING_CHANNEL = "floatwatch/pairing"
        /** A call without what it needs: a fault in the app, not on the phone. */
        const val ERROR_BAD_REQUEST = "bad_request"
        /** Anything unexpected. */
        const val ERROR_UNAVAILABLE = "unavailable"

        const val STATUS_CHANNEL = "floatwatch/status"
        /** Sent to Dart when a background job changes state; carries nothing. */
        const val METHOD_STATUS_CHANGED = "statusChanged"
        const val REQUEST_SMS = 4101
        val SMS_PERMISSIONS = arrayOf(
            Manifest.permission.RECEIVE_SMS,
            Manifest.permission.READ_SMS,
        )
    }
}
