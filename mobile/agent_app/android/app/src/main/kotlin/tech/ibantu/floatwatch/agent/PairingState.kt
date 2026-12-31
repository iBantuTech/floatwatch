package tech.ibantu.floatwatch.agent

/**
 * Which device this phone is, and whether it may capture. Rules only: no
 * Android, no storage and no logs, so unit tests cover all of it.
 * [CaptureStore] saves the state and applies these rules under its lock.
 *
 * Pairing has two steps, because the claim happens on the server in between:
 *
 * 1. [prepare] keeps the inbox position from just before the claim.
 * 2. [complete] pairs the phone, and capture starts from that position. So a
 *    message that arrives while the claim is under way is still captured.
 *
 * A state never changes. Every step returns a new one, or the same one when
 * the step is refused or has nothing to do.
 */
data class PairingState(
    val phase: Phase = Phase.NOT_PAIRED,
    /** The current device; still set after it has ended, null if not paired. */
    val deviceId: String? = null,
    val pairedAtMillis: Long? = null,
    val endedAtMillis: Long? = null,
    /** Why the device ended; null also when the stored reason is unknown. */
    val endReason: EndReason? = null,
    /** The position kept for a claim whose outcome is not known yet. */
    val pendingStart: CaptureStore.Position? = null,
    /** Devices this phone was before the current one, oldest first. */
    val earlierDevices: List<EarlierDevice> = emptyList(),
) {

    /** [stored] is the name in storage; changing one loses the pairing. */
    enum class Phase(val stored: String) {
        NOT_PAIRED("not_paired"),
        PAIRED("paired"),
        ENDED("ended"),
    }

    /** [stored] is the name in storage and on the channel to Dart. */
    enum class EndReason(val stored: String) {
        /** The owner unpaired this phone or paired another one. */
        UNPAIRED("unpaired"),

        /** The phone's own sign-in, or its device on the server, is gone. */
        SIGN_IN_LOST("sign_in_lost"),
    }

    data class EarlierDevice(
        val deviceId: String,
        val pairedAtMillis: Long?,
        val endedAtMillis: Long?,
        val reason: EndReason?,
    ) {
        override fun toString() = "EarlierDevice(${shortId(deviceId)}, ${reason?.stored})"
    }

    // The three results are plain classes: a data class would print the full
    // device id in its toString().

    /** The answer of [prepare]; [error] is null when it worked. */
    class Prepared(val state: PairingState, val error: String?)

    /** The answer of [complete]; [start] is where capture must start, if new. */
    class Completed(
        val state: PairingState,
        val error: String?,
        val start: CaptureStore.Position?,
    )

    /** The answer of [startRun]: an [error], or the device and where to read from. */
    class Run(val error: String?, val deviceId: String?, val from: CaptureStore.Position?)

    /** Arrivals are recorded for the deleted-message check only while paired. */
    val recordsArrivals: Boolean get() = phase == Phase.PAIRED

    /** Keeps [start] for the claim that follows, in place of an older one. */
    fun prepare(start: CaptureStore.Position): Prepared =
        if (phase == Phase.PAIRED) {
            Prepared(this, ERROR_ALREADY_PAIRED)
        } else {
            Prepared(copy(pendingStart = start), null)
        }

    /**
     * The claim worked: this phone is now [deviceId]. Repeating it for the
     * current device is a success that changes nothing, so the start of
     * capture cannot move. A device that ended can never come back.
     */
    fun complete(deviceId: String, nowMillis: Long): Completed {
        if (phase == Phase.PAIRED && deviceId == this.deviceId) return Completed(this, null, null)

        val known = deviceId == this.deviceId || earlierDevices.any { it.deviceId == deviceId }
        if (deviceId.isBlank() || known) return Completed(this, ERROR_BAD_DEVICE, null)

        val start = pendingStart
        if (phase == Phase.PAIRED || start == null) return Completed(this, ERROR_NO_START, null)

        val before = this.deviceId?.let {
            EarlierDevice(it, pairedAtMillis, endedAtMillis, endReason)
        }
        val paired = PairingState(
            phase = Phase.PAIRED,
            deviceId = deviceId,
            pairedAtMillis = nowMillis,
            earlierDevices = (earlierDevices + listOfNotNull(before)).takeLast(MAX_EARLIER_DEVICES),
        )
        return Completed(paired, null, start)
    }

    /**
     * Ends [deviceId]. Nothing changes when the phone is another device by
     * now, or when it has already ended: the first time and reason stay.
     */
    fun end(deviceId: String, reason: EndReason, nowMillis: Long): PairingState =
        if (phase == Phase.PAIRED && deviceId == this.deviceId) {
            copy(phase = Phase.ENDED, endedAtMillis = nowMillis, endReason = reason)
        } else {
            this
        }

    /** Whether a capture run may start, given the saved [position]. */
    fun startRun(position: CaptureStore.Position?): Run = when {
        phase != Phase.PAIRED -> Run(ERROR_NOT_PAIRED, null, null)
        position == null -> Run(ERROR_NO_START, null, null)
        else -> Run(null, deviceId, position)
    }

    /**
     * Whether a run that started as [deviceId] may still save. Yes when the
     * device has just ended, because its messages were read while it was
     * paired. No once the phone is another device.
     */
    fun maySave(deviceId: String): Boolean =
        phase != Phase.NOT_PAIRED && deviceId == this.deviceId

    /** Never the full device id, in case a state ever reaches a log. */
    override fun toString() =
        "PairingState(${phase.stored}, device ${shortId(deviceId)}, " +
            "snapshot ${pendingStart != null}, earlier ${earlierDevices.size})"

    companion object {
        const val MAX_EARLIER_DEVICES = 10

        const val ERROR_NOT_PAIRED = "not_paired"
        const val ERROR_ALREADY_PAIRED = "already_paired"

        /** No inbox position to start from. */
        const val ERROR_NO_START = "no_start"

        /** A blank device id, or one this phone has already been. */
        const val ERROR_BAD_DEVICE = "bad_device"

        /** The first 8 characters: the most that a log or a screen may show. */
        fun shortId(deviceId: String?): String = deviceId?.take(8) ?: "none"

        /**
         * The state from its stored values. An unknown phase, or a paired or
         * ended phone without a device id, counts as not paired, so damaged
         * storage never leads to capture. Values that do not belong to the
         * phase are dropped.
         */
        fun restore(
            storedPhase: String?,
            deviceId: String?,
            pairedAtMillis: Long? = null,
            endedAtMillis: Long? = null,
            storedEndReason: String? = null,
            pendingStart: CaptureStore.Position? = null,
            earlierDevices: List<EarlierDevice> = emptyList(),
        ): PairingState {
            val phase = Phase.entries.firstOrNull { it.stored == storedPhase }
            return when {
                deviceId.isNullOrBlank() || phase == null || phase == Phase.NOT_PAIRED ->
                    PairingState(pendingStart = pendingStart, earlierDevices = earlierDevices)

                phase == Phase.PAIRED -> PairingState(
                    phase = phase,
                    deviceId = deviceId,
                    pairedAtMillis = pairedAtMillis,
                    earlierDevices = earlierDevices,
                )

                else -> PairingState(
                    phase = phase,
                    deviceId = deviceId,
                    pairedAtMillis = pairedAtMillis,
                    endedAtMillis = endedAtMillis,
                    endReason = EndReason.entries.firstOrNull { it.stored == storedEndReason },
                    pendingStart = pendingStart,
                    earlierDevices = earlierDevices,
                )
            }
        }
    }
}

/**
 * Every value [CaptureStore] keeps, and what a new pairing does with it.
 * [CaptureStore] takes its names from here, so no value can be stored without
 * a decision about it.
 */
enum class StoredKey(val key: String, val atPairing: AtPairing) {
    POSITION_SET("position_set", AtPairing.WRITTEN),
    POSITION_DATE("position_date_millis", AtPairing.WRITTEN),
    POSITION_ID("position_inbox_id", AtPairing.WRITTEN),

    CAPTURE_STATE("capture_state", AtPairing.WRITTEN),
    DEVICE_ID("device_id", AtPairing.WRITTEN),
    PAIRED_AT("paired_at", AtPairing.WRITTEN),
    ENDED_AT("ended_at", AtPairing.WRITTEN),
    END_REASON("end_reason", AtPairing.WRITTEN),
    PENDING_START_DATE("pending_start_date_millis", AtPairing.WRITTEN),
    PENDING_START_ID("pending_start_inbox_id", AtPairing.WRITTEN),
    EARLIER_DEVICES("earlier_devices", AtPairing.WRITTEN),

    TOTAL_RECEIVED("total_received", AtPairing.CLEARED),
    TOTAL_PARSED("total_parsed", AtPairing.CLEARED),
    TOTAL_UNKNOWN("total_unknown", AtPairing.CLEARED),
    TOTAL_DUPLICATES("total_duplicates", AtPairing.CLEARED),
    TOTAL_BY_TYPE("total_by_type", AtPairing.CLEARED),
    LAST_RUN_AT("last_run_at", AtPairing.CLEARED),
    LAST_RUN_TRIGGER("last_run_trigger", AtPairing.CLEARED),
    LAST_RUN_RECEIVED("last_run_received", AtPairing.CLEARED),
    LAST_ERROR("last_error", AtPairing.CLEARED),
    LAST_REFERENCE("last_reference", AtPairing.CLEARED),
    LAST_CAPTURE_AT("last_capture_at", AtPairing.CLEARED),

    PENDING_ARRIVALS("pending_arrivals", AtPairing.CLEARED),
    CAPTURED_ROWS("captured_rows", AtPairing.CLEARED),
    RECENT_MATCHES("recent_matches", AtPairing.CLEARED),
    DELETED_BEFORE_READ("deleted_before_read", AtPairing.CLEARED),
    LAST_DELETED_ARRIVAL_AT("last_deleted_arrival_at", AtPairing.CLEARED),
    ARRIVALS_OVERFLOW("arrivals_overflow", AtPairing.CLEARED),

    /** Kept, so an arrival id is never used twice, also across pairings. */
    ARRIVAL_SEQ("arrival_seq", AtPairing.KEPT);

    enum class AtPairing {
        /** Removed: it describes the time before this pairing. */
        CLEARED,

        /** Set or removed by the pairing itself. */
        WRITTEN,

        /** Left as it is. */
        KEPT,
    }
}
