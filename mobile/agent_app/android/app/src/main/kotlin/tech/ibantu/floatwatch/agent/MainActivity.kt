package tech.ibantu.floatwatch.agent

import android.Manifest
import android.content.pm.PackageManager
import android.os.Bundle
import androidx.work.WorkManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * The app's screen. Also answers the debug screen on `floatwatch/status`:
 * the capture status, the SMS permission request, and the catch-up run when
 * the app opens. Active only while the app is open.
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
            // The first run sets the starting position straight away.
            CaptureWorker.enqueue(applicationContext, CaptureStore.TRIGGER_APP_START)
        }
        pendingPermission?.success(granted)
        pendingPermission = null
    }

    private companion object {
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
