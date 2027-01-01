package com.linktomac.android

/**
 * Pure Kotlin state machine for the mandatory 6-step onboarding flow.
 * Free of Android framework imports so it is directly JVM unit-testable.
 */
enum class OnboardingStep(val id: String) {
    WELCOME("welcome"),
    ACCOUNT("account"),
    DEVICE_NAME("device_name"),
    PERMISSIONS("permissions"),
    PAIRING("pairing"),
    READY("ready"),
    COMPLETED("completed");

    companion object {
        const val CURRENT_VERSION = 1

        val FLOW_ORDER: List<OnboardingStep> = listOf(
            WELCOME, ACCOUNT, DEVICE_NAME, PERMISSIONS, PAIRING, READY
        )

        fun fromId(raw: String?): OnboardingStep =
            values().firstOrNull { it.id == raw } ?: WELCOME
    }
}

enum class OnboardingMode {
    FIRST_LAUNCH,
    REOPEN,
    ADD_CONNECTION,
}

enum class LoginStatus(val id: String) {
    SIGNED_OUT("signed_out"),
    SIGNED_IN("signed_in"),
}

data class OnboardingSnapshot(
    val version: Int = 0,
    val completed: Boolean = false,
    val step: OnboardingStep = OnboardingStep.WELCOME,
    val loginStatus: LoginStatus = LoginStatus.SIGNED_OUT,
    val lastSyncedUid: String? = null,
    val deviceDisplayName: String = "",
    val skippedPermissions: Set<String> = emptySet(),
    val pendingPermissionKey: String? = null,
)

object OnboardingStateMachine {
    private const val MAX_DEVICE_NAME_LEN = 40

    fun sanitizeDeviceName(raw: String?, fallback: String): String {
        val cleaned = raw
            .orEmpty()
            .trim()
            .replace(Regex("[\\r\\n\\t]+"), " ")
            .replace(Regex("\\s{2,}"), " ")
            .take(MAX_DEVICE_NAME_LEN)
            .trim()
        return cleaned.ifBlank { fallback.trim().take(MAX_DEVICE_NAME_LEN).ifBlank { "Android Phone" } }
    }

    /**
     * Mandatory login & compulsory onboarding gate:
     * Users can only enter the main app once signed in AND onboarding is completed
     * at [OnboardingStep.CURRENT_VERSION].
     */
    fun mustShowOnboarding(snapshot: OnboardingSnapshot, isCurrentlySignedIn: Boolean): Boolean {
        if (!isCurrentlySignedIn) return true
        if (!snapshot.completed) return true
        if (snapshot.version < OnboardingStep.CURRENT_VERSION) return true
        return false
    }

    /** Resolves which step to display on launch/resume. */
    fun initialStep(
        snapshot: OnboardingSnapshot,
        mode: OnboardingMode,
        isCurrentlySignedIn: Boolean,
    ): OnboardingStep = when (mode) {
        OnboardingMode.ADD_CONNECTION -> OnboardingStep.PAIRING
        OnboardingMode.REOPEN -> OnboardingStep.WELCOME
        OnboardingMode.FIRST_LAUNCH -> when {
            !isCurrentlySignedIn -> {
                if (snapshot.step == OnboardingStep.ACCOUNT) OnboardingStep.ACCOUNT
                else OnboardingStep.WELCOME
            }
            snapshot.step == OnboardingStep.WELCOME ||
                snapshot.step == OnboardingStep.ACCOUNT ||
                snapshot.step == OnboardingStep.COMPLETED -> OnboardingStep.DEVICE_NAME
            else -> snapshot.step
        }
    }

    fun nextStep(current: OnboardingStep, isCurrentlySignedIn: Boolean): OnboardingStep = when (current) {
        OnboardingStep.WELCOME -> OnboardingStep.ACCOUNT
        OnboardingStep.ACCOUNT -> if (isCurrentlySignedIn) OnboardingStep.DEVICE_NAME else OnboardingStep.ACCOUNT
        OnboardingStep.DEVICE_NAME -> OnboardingStep.PERMISSIONS
        OnboardingStep.PERMISSIONS -> OnboardingStep.PAIRING
        OnboardingStep.PAIRING -> OnboardingStep.READY
        OnboardingStep.READY -> OnboardingStep.COMPLETED
        OnboardingStep.COMPLETED -> OnboardingStep.COMPLETED
    }

    fun previousStep(current: OnboardingStep): OnboardingStep = when (current) {
        OnboardingStep.WELCOME -> OnboardingStep.WELCOME
        OnboardingStep.ACCOUNT -> OnboardingStep.WELCOME
        OnboardingStep.DEVICE_NAME -> OnboardingStep.ACCOUNT
        OnboardingStep.PERMISSIONS -> OnboardingStep.DEVICE_NAME
        OnboardingStep.PAIRING -> OnboardingStep.PERMISSIONS
        OnboardingStep.READY -> OnboardingStep.PAIRING
        OnboardingStep.COMPLETED -> OnboardingStep.READY
    }

    fun progressFraction(step: OnboardingStep): Float {
        val idx = OnboardingStep.FLOW_ORDER.indexOf(step)
        return if (idx < 0) 1f else (idx + 1).toFloat() / OnboardingStep.FLOW_ORDER.size.toFloat()
    }

    fun stepNumber(step: OnboardingStep): Int {
        val idx = OnboardingStep.FLOW_ORDER.indexOf(step)
        return if (idx < 0) OnboardingStep.FLOW_ORDER.size else idx + 1
    }

    fun shouldFlushAccountState(previousUid: String?, newUid: String?): Boolean =
        !previousUid.isNullOrBlank() && previousUid != newUid

    /** Filters permission keys for the active distribution flavor (`companion` vs `full`). */
    fun permissionOrderForFlavor(isFullFlavor: Boolean): List<PermissionKey> =
        if (isFullFlavor) SettingsIntents.PERMISSION_ORDER
        else SettingsIntents.PERMISSION_ORDER.filterNot {
            it == PermissionKey.NOTIFICATIONS_ACCESS ||
                it == PermissionKey.ACCESSIBILITY ||
                it == PermissionKey.COMMS_SMS_PHONE
        }

    /** True when Google Play / prominent disclosure modal must appear before opening Settings. */
    fun requiresProminentDisclosure(key: PermissionKey): Boolean =
        key == PermissionKey.NOTIFICATIONS_ACCESS ||
            key == PermissionKey.ACCESSIBILITY ||
            key == PermissionKey.COMMS_SMS_PHONE

    fun disclosureText(key: PermissionKey): Pair<String, String> = when (key) {
        PermissionKey.NOTIFICATIONS_ACCESS ->
            "Notification access disclosure" to
                "LinkToMac reads notification titles, text, and reply actions so you can view and reply to them on your paired Mac. Notification content is sent directly between your devices and is not uploaded to cloud servers or shared for ads."
        PermissionKey.ACCESSIBILITY ->
            "Accessibility service disclosure" to
                "LinkToMac uses Android's AccessibilityService API only to perform taps, scrolling, typing, and screenshots that you trigger from your paired Mac. It does not log keystrokes, collect background data, or change settings on its own."
        PermissionKey.COMMS_SMS_PHONE ->
            "Calls, SMS, and contacts disclosure" to
                "LinkToMac accesses SMS messages, call state, and contacts so you can view threads, reply to messages, and answer calls from your paired Mac. Message and contact content stays between your phone and paired Mac."
        else ->
            "Permission disclosure" to
                "LinkToMac requests this permission only for the feature you enable."
    }

    const val ALL_FILES_DISCLOSURE_TITLE = "All files access disclosure"
    const val ALL_FILES_DISCLOSURE_BODY =
        "LinkToMac uses All files access so you can browse Downloads, Quick Share, PDFs, ZIPs, and other folders from your paired Mac. Files transfer directly between your devices and are not uploaded to cloud servers."
}
