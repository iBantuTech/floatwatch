package tech.ibantu.floatwatch.agent

/**
 * The one place on the Android side that decides which SMS senders count.
 *
 * The receiver and the inbox query both use it, so they never disagree. It
 * matches the Dart rule (trimmed, any case): `EcocashParser.acceptsSender`
 * and the `testSender` rule in `processInboxBatch`.
 *
 * Never log an address checked here: a personal sender's number must not
 * reach a log.
 */
object SenderRules {
    /** Must match the sender `EcocashParser` accepts in floatwatch_core. */
    const val ECOCASH = "+263164USD"

    /**
     * Debug builds only: the owner's second phone, from the git-ignored
     * local.properties. Empty in release and profile builds.
     */
    val testSender: String
        get() = BuildConfig.TEST_SENDER.trim()

    /** True when [address] is EcoCash, or the test sender when one is set. */
    fun isAccepted(address: String?): Boolean {
        val sender = address?.trim()?.uppercase() ?: return false
        if (sender.isEmpty()) return false
        if (sender == ECOCASH) return true
        val test = testSender.uppercase()
        return test.isNotEmpty() && sender == test
    }

    /** The exact sender values the inbox query asks for. */
    fun querySenders(): List<String> =
        if (testSender.isEmpty()) listOf(ECOCASH) else listOf(ECOCASH, testSender)
}
