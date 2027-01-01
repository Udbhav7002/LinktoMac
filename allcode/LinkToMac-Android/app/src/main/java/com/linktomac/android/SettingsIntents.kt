/*
 * SettingsIntents — the matrix-derived, pure core of the setup journey.
 *
 * Every deep link, fallback chain and instruction string here is verified
 * truth from docs/design/ANDROID_SETTINGS_MATRIX.md (hands-on API 35 emulator
 * evidence + AOSP source + cited OEM research). The composable layer
 * (SetupJourney.kt) only renders what this file decides.
 *
 * DESIGN RULES
 *  - The pure core (intentSpecsFor, detectOem, stepCopy, pendingSteps …)
 *    touches no Android classes, so SettingsIntentsTest can enforce the
 *    matrix word-for-word on the JVM. Action strings are kept as literals
 *    (not Settings.* reads) so the object never loads Android classes.
 *  - No @SystemApi actions anywhere: ACTION_ACCESSIBILITY_DETAILS_SETTINGS
 *    is SystemApi and threw when started on the emulator (matrix §0.1) —
 *    a test sweeps every chain for it.
 *  - Every chain ends in ACTION_APPLICATION_DETAILS_SETTINGS, the one deep
 *    link that works on every OEM (matrix §6).
 *  - NO superset bundles: each [PermissionKey] detects and opens ONLY its own
 *    controls. Runtime permission groups (camera, mic, SMS, phone, contacts,
 *    files) have no Settings screen (matrix §5) — their chain is App info,
 *    where the per-group toggles live.
 *  - Voice: never mentions Google or Firebase, never says "developer
 *    options" without the enable path (the journey has no USB step, so the
 *    wording below never mentions it at all), and follows the house copy
 *    rules (no ':' or '/' — enforced by test).
 */
package com.linktomac.android

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.core.content.ContextCompat

/** The permissions the setup journey can walk the user through, in user value. */
enum class PermissionKey {
    NOTIFICATIONS_ACCESS,
    ACCESSIBILITY,
    BATTERY,
    CAMERA_MIC,
    COMMS_SMS_PHONE,
    FILES,
}

/** One permission's live state snapshot, as the journey renders it. */
data class PermissionState(
    val key: PermissionKey,
    val granted: Boolean,
    val optional: Boolean,
)

/**
 * The device maker family, detected from [Build.MANUFACTURER]. Per-OEM
 * differences in this file are instruction wording (matrix §7) plus the
 * documented battery-chain policy; the deep-link chains themselves are the
 * AOSP actions every OEM registers (matrix §6).
 */
enum class Oem {
    /** Google/Pixel and anything unknown — stock Android paths (matrix default). */
    STOCK,

    /** Samsung One UI. */
    SAMSUNG,

    /** Xiaomi MIUI / HyperOS (Redmi and POCO ship the same manufacturer). */
    XIAOMI,

    /** ColorOS / OxygenOS family — OPPO, OnePlus, realme, oplus. */
    OPPO,
}

object SettingsIntents {

    private const val TAG = "SettingsIntents"

    /**
     * The app's application id (no build-type suffix exists, so this equals
     * [Context.packageName] in every variant). Used as the default for the
     * package data URIs; [launchTracked] always rebuilds specs with the live
     * [Context.packageName] instead.
     */
    const val APP_PACKAGE = "com.linktomac.android"

    /**
     * The accessibility service label AFTER the rename — the literal row the
     * user sees on the accessibility screen (matrix §2, service detail page
     * title = the manifest label). Must stay in sync with AndroidManifest.xml.
     */
    const val ACCESSIBILITY_SERVICE_LABEL = "LinkToMac Remote Control & Mirror"

    // ------------------------------------------------------------------
    // Verified deep-link actions (matrix §0.1). Literals, not Settings.*
    // reads, so the pure core stays JVM-testable.
    // ------------------------------------------------------------------
    private const val ACTION_NOTIFICATION_LISTENER = "android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS"
    private const val ACTION_ACCESSIBILITY = "android.settings.ACCESSIBILITY_SETTINGS"
    private const val ACTION_REQUEST_IGNORE_BATTERY = "android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS"
    private const val ACTION_IGNORE_BATTERY_LIST = "android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS"
    private const val ACTION_APP_INFO = "android.settings.APPLICATION_DETAILS_SETTINGS"

    // ------------------------------------------------------------------
    // Pure journey model — step ordering + skip-granted (unit-tested).
    // ------------------------------------------------------------------

    /** Journey order by user value — required steps first, optional last. */
    val PERMISSION_ORDER: List<PermissionKey> = listOf(
        PermissionKey.NOTIFICATIONS_ACCESS,
        PermissionKey.ACCESSIBILITY,
        PermissionKey.BATTERY,
        PermissionKey.CAMERA_MIC,
        PermissionKey.COMMS_SMS_PHONE,
        PermissionKey.FILES,
    )

    /** The clearly-marked optional steps (webcam, calls and files features). */
    val OPTIONAL_KEYS: Set<PermissionKey> = setOf(
        PermissionKey.CAMERA_MIC,
        PermissionKey.COMMS_SMS_PHONE,
        PermissionKey.FILES,
    )

    /** All six keys as render-ready [PermissionState] snapshots. */
    fun permissionStateList(states: Map<PermissionKey, Boolean>): List<PermissionState> =
        PERMISSION_ORDER.map { PermissionState(it, states[it] == true, it in OPTIONAL_KEYS) }

    /** Ordered steps still to do — granted ones are skipped. */
    fun pendingSteps(states: Map<PermissionKey, Boolean>): List<PermissionKey> =
        PERMISSION_ORDER.filter { states[it] != true }

    /**
     * Remaining steps from the frozen open-order, minus everything granted
     * since (done) and everything the user declined for now (skipped).
     */
    fun remainingSteps(
        total: List<PermissionKey>,
        done: Set<PermissionKey>,
        skipped: Set<PermissionKey>,
    ): List<PermissionKey> = total.filter { it !in done && it !in skipped }

    // ------------------------------------------------------------------
    // OEM detection (matrix §0.2 — compare case-insensitively; on real
    // devices Build.MANUFACTURER is "Google" while BRAND is "google").
    // ------------------------------------------------------------------

    /** Maps a raw [Build.MANUFACTURER] value (or null) to an [Oem] family. */
    fun detectOem(manufacturer: String?): Oem {
        val m = manufacturer?.lowercase()?.trim().orEmpty()
        return when (m) {
            "samsung" -> Oem.SAMSUNG
            "xiaomi" -> Oem.XIAOMI
            "oppo", "oplus", "oneplus", "realme" -> Oem.OPPO
            else -> Oem.STOCK
        }
    }

    /** The OEM family for this device. */
    fun currentOem(): Oem = detectOem(Build.MANUFACTURER)

    // ------------------------------------------------------------------
    // Permission detection — each key checks ONLY its own controls.
    // ------------------------------------------------------------------

    /**
     * Live state of every journey permission.
     *
     * - NOTIFICATIONS_ACCESS — the notification listener is enabled in
     *   Settings and actively bound ([LinkNotificationService.isListenerBound]).
     * - ACCESSIBILITY — [LinkTouchAccessibilityService] is connected.
     * - BATTERY — the app is on the battery-optimization allowlist.
     * - CAMERA_MIC / COMMS_SMS_PHONE / FILES — every permission in that
     *   group's own bundle is granted (no superset bundles, matrix §5).
     */
    fun permissionStates(context: Context): Map<PermissionKey, Boolean> {
        val notificationsEnabledInSettings = try {
            val raw = Settings.Secure.getString(
                context.contentResolver, "enabled_notification_listeners"
            ).orEmpty()
            raw.split(':').any { entry ->
                android.content.ComponentName.unflattenFromString(entry)?.packageName == context.packageName
            }
        } catch (_: Exception) {
            false
        }
        val notifications = notificationsEnabledInSettings && LinkNotificationService.isListenerBound

        val battery = try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.isIgnoringBatteryOptimizations(context.packageName) == true
        } catch (_: Exception) {
            false
        }

        fun granted(permission: String): Boolean =
            ContextCompat.checkSelfPermission(context, permission) ==
                PackageManager.PERMISSION_GRANTED

        val cameraMic = granted(Manifest.permission.CAMERA) &&
            granted(Manifest.permission.RECORD_AUDIO)

        val comms = COMMS_PERMISSIONS.all { granted(it) }

        val files = if (Build.VERSION.SDK_INT >= 34) {
            (granted(Manifest.permission.READ_MEDIA_IMAGES) &&
                granted(Manifest.permission.READ_MEDIA_VIDEO)) ||
                granted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            granted(Manifest.permission.READ_MEDIA_IMAGES) &&
                granted(Manifest.permission.READ_MEDIA_VIDEO)
        } else {
            granted(Manifest.permission.READ_EXTERNAL_STORAGE)
        }

        return mapOf(
            PermissionKey.NOTIFICATIONS_ACCESS to notifications,
            PermissionKey.ACCESSIBILITY to (LinkTouchAccessibilityService.instance != null),
            PermissionKey.BATTERY to battery,
            PermissionKey.CAMERA_MIC to cameraMic,
            PermissionKey.COMMS_SMS_PHONE to comms,
            PermissionKey.FILES to files,
        )
    }

    /** True on Android <13 or when POST_NOTIFICATIONS runtime permission is granted. */
    fun hasPostNotificationsPermission(context: Context): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                context, Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }

    /** The Calls/SMS/Contacts group's own bundle — nothing else rides in it. */
    private val COMMS_PERMISSIONS = arrayOf(
        Manifest.permission.SEND_SMS,
        Manifest.permission.READ_SMS,
        Manifest.permission.READ_CONTACTS,
        Manifest.permission.READ_PHONE_STATE,
        Manifest.permission.ANSWER_PHONE_CALLS,
        Manifest.permission.CALL_PHONE,
    )

    // ------------------------------------------------------------------
    // Intent chains (matrix §6). Pure — [IntentSpec] descriptions first,
    // real Intents only at launch time.
    // ------------------------------------------------------------------

    /**
     * One link in a fallback chain. [data] is a full data URI such as
     * "package:com.linktomac.android" or null when the action needs none.
     */
    data class IntentSpec(val action: String, val data: String? = null) {

        /** Real [Intent] for this spec (launch time only — Android classes). */
        fun toIntent(): Intent {
            val intent = Intent(action)
            if (data != null) intent.data = Uri.parse(data)
            return intent
        }

        /** Pure description used for diagnostics and tests. */
        fun describe(): String = if (data == null) action else "$action $data"

        /** Plain-language name for the UI diagnostics line — never raw actions. */
        fun describeHuman(): String = when {
            action.contains("APPLICATION_DETAILS") || action == ACTION_APP_INFO -> "Opens App info"
            action.contains("ACCESSIBILITY") -> "Opens Accessibility settings"
            action.contains("NOTIFICATION_LISTENER") -> "Opens Notification access"
            action.contains("IGNORE_BATTERY") || action.contains("BATTERY") -> "Opens Battery settings"
            action.contains("DEVELOPMENT") -> "Opens Developer options"
            else -> "Opens system settings"
        }
    }

    /** The universal fallback — App info for a package (matrix §6.5). */
    fun appInfoSpec(packageName: String = APP_PACKAGE): IntentSpec =
        IntentSpec(ACTION_APP_INFO, "package:$packageName")

    /**
     * Ordered deep-link → fallback chain for [key] on [oem] (matrix §6).
     *
     * Per-OEM branches (documented, matrix-verified):
     *  - The chains themselves are identical across OEMs: Samsung registers
     *    the AOSP actions (renames screens only), MIUI/HyperOS and ColorOS
     *    keep them, and no matrix row prescribes an OEM-specific intent
     *    extra. The per-OEM truth lives in [stepCopy]'s instruction wording
     *    and, for BATTERY, in the manual-path guidance those words point to.
     *  - BATTERY starts with the direct allowlist dialog (works on stock,
     *    silently swallowed by some MIUI builds — the copy covers the manual
     *    path for exactly that case).
     *  - Runtime-permission keys have no Settings deep link (matrix §5) —
     *    their chain is App info alone, where the per-group toggles live.
     */
    @Suppress("UNUSED_PARAMETER") // oem stays in the signature: chains are OEM-identical per matrix §6
    fun intentSpecsFor(
        key: PermissionKey,
        oem: Oem,
        packageName: String = APP_PACKAGE,
    ): List<IntentSpec> = when (key) {
        PermissionKey.NOTIFICATIONS_ACCESS -> listOf(
            IntentSpec(ACTION_NOTIFICATION_LISTENER),
            appInfoSpec(packageName),
        )
        PermissionKey.ACCESSIBILITY -> listOf(
            IntentSpec(ACTION_ACCESSIBILITY),
            appInfoSpec(packageName),
        )
        PermissionKey.BATTERY -> listOf(
            IntentSpec(ACTION_REQUEST_IGNORE_BATTERY, "package:$packageName"),
            IntentSpec(ACTION_IGNORE_BATTERY_LIST),
            appInfoSpec(packageName),
        )
        // Matrix §5 — runtime grants happen in their dialog or under
        // App info → Permissions; there is no Settings pane to deep-link.
        PermissionKey.CAMERA_MIC, PermissionKey.COMMS_SMS_PHONE, PermissionKey.FILES -> listOf(
            appInfoSpec(packageName),
        )
    }

    /** Android-facing chain — real [Intent]s in launch order. */
    fun intentFor(key: PermissionKey, oem: Oem): List<Intent> =
        intentSpecsFor(key, oem).map { it.toIntent() }

    /** App info for this app — the restricted-settings unlock surface. */
    fun appInfoIntent(context: Context): Intent =
        appInfoSpec(context.packageName).toIntent()

    // ------------------------------------------------------------------
    // Launching (Android side) — try in order, fall back on failure,
    // report which link fired (diagnostics only).
    // ------------------------------------------------------------------

    /**
     * Fires the first working intent of [key]'s chain. True when something
     * opened; which link fired is in the log for diagnostics only.
     */
    fun launchBest(context: Context, key: PermissionKey): Boolean {
        val fired = launchTracked(context, key)
        if (fired != null) {
            Log.i(TAG, "setup deep link fired — key=$key, intent=$fired")
        }
        return fired != null
    }

    /**
     * [launchBest] with the fired link described for diagnostics, or null
     * when every link failed. Skips the battery dialog when the app does
     * not hold REQUEST_IGNORE_BATTERY_OPTIMIZATIONS (it does — declared in
     * the manifest — but the guard keeps the chain honest without it).
     */
    fun launchTracked(context: Context, key: PermissionKey): String? {
        val oem = currentOem()
        var specs = intentSpecsFor(key, oem, context.packageName)
        if (key == PermissionKey.BATTERY) {
            val canAsk = ContextCompat.checkSelfPermission(
                context, Manifest.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!canAsk) {
                specs = specs.filterNot { it.action == ACTION_REQUEST_IGNORE_BATTERY }
            }
        }
        for (spec in specs) {
            try {
                val intent = spec.toIntent()
                if (context !is android.app.Activity) {
                    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(intent)
                return spec.describe()
            } catch (_: ActivityNotFoundException) {
                // Rare: some Samsung/OPPO builds drop AOSP panes (matrix §6) —
                // fall through to the next link, ending at App info.
                continue
            } catch (_: SecurityException) {
                // The battery dialog can throw without the manifest permission.
                continue
            }
        }
        return null
    }

    // ------------------------------------------------------------------
    // Restricted settings (matrix §0.3) — sideloaded apps on Android 13+
    // must unlock "Allow restricted settings" before Accessibility and
    // Notification listener toggles respond. There is no API to detect the
    // lock, so the journey shows the remedy first and links App info, where
    // the ⋮ menu lives — identical wording on every OEM because the
    // App-info UI is AOSP-based (matrix §0.3 note).
    // ------------------------------------------------------------------

    /** True when this step may hit the Restricted setting popup (Android 13+). */
    fun needsRestrictedGuidance(key: PermissionKey, sdkInt: Int): Boolean =
        sdkInt >= 33 && (key == PermissionKey.ACCESSIBILITY || key == PermissionKey.NOTIFICATIONS_ACCESS)

    /** The three remedy steps shown inline, verbatim from the matrix remedy. */
    val RESTRICTED_GUIDANCE_STEPS: List<String> = listOf(
        "Open Settings → Apps → LinkToMac — tap See all apps if it isn't listed",
        "Tap the More menu (⋮) and choose Allow restricted settings",
        "Follow the prompt, then come back and tap Open the settings screen",
    )

    // ------------------------------------------------------------------
    // Instruction copy (matrix §7) — plain language, quotes the real
    // screen names word-for-word, branched by OEM.
    // ------------------------------------------------------------------

    /** What a journey step shows: the why, the how, and the honest variant note. */
    data class StepCopy(
        val why: String,
        val instruction: String,
        val variantHint: String?,
    )

    private fun whyFor(key: PermissionKey): String = when (key) {
        PermissionKey.NOTIFICATIONS_ACCESS ->
            "So your phone's notifications show up on the Mac and you can reply from there."
        PermissionKey.ACCESSIBILITY ->
            "So taps, typing and scrolling on the Mac actually control your phone."
        PermissionKey.BATTERY ->
            "So the connection stays alive when the screen turns off."
        PermissionKey.CAMERA_MIC ->
            "The Mac can borrow this phone's camera and microphone."
        PermissionKey.COMMS_SMS_PHONE ->
            "See and answer calls and messages on the Mac."
        PermissionKey.FILES ->
            "Move photos and files between your phone and Mac."
    }

    private fun instructionFor(key: PermissionKey, oem: Oem, sdkInt: Int): String = when (key) {
        PermissionKey.NOTIFICATIONS_ACCESS -> when (oem) {
            Oem.STOCK -> if (sdkInt >= 35) {
                // Renamed on Android 15 (matrix §1.1, DEVICE evidence).
                "Open Settings → Notifications → Notification read, reply & control and set LinkToMac to Allow."
            } else {
                "Open Settings → Notifications → Device & app notifications and set LinkToMac to Allow."
            }
            Oem.SAMSUNG ->
                "Open Settings → Notifications → Advanced settings → Device & app notifications, tap LinkToMac, and switch on Allow notification access."
            Oem.XIAOMI ->
                "Open Settings → Privacy → Manage → Special app access → Notification access and allow LinkToMac."
            Oem.OPPO ->
                "Open Settings → Apps → Special app access → Device & app notifications and allow LinkToMac."
        }
        PermissionKey.ACCESSIBILITY -> when (oem) {
            Oem.STOCK ->
                "Open Settings → Accessibility → Downloaded apps → $ACCESSIBILITY_SERVICE_LABEL and turn on Use $ACCESSIBILITY_SERVICE_LABEL."
            Oem.SAMSUNG ->
                "Open Settings → Accessibility → Installed apps → LinkToMac and turn the service on."
            Oem.XIAOMI ->
                "Open Settings → Additional settings → Accessibility → Downloaded services → LinkToMac and turn it on."
            Oem.OPPO ->
                "Open Settings → Accessibility → Installed services and turn LinkToMac on — some versions nest it under Additional Settings → Accessibility."
        }
        PermissionKey.BATTERY -> when (oem) {
            Oem.STOCK ->
                "Tap Allow on the “Let app always run in background?” prompt — or open Settings → Apps → LinkToMac → App battery usage and enable Allow background usage."
            Oem.SAMSUNG ->
                "Open Settings → Battery and device care → Battery → Background usage limits → Deep sleeping apps, remove LinkToMac from the list, then add it under Never sleeping apps."
            Oem.XIAOMI ->
                "Open Settings → Apps → Manage apps → LinkToMac — switch Autostart on, then open Battery saver and choose No restrictions."
            Oem.OPPO ->
                "Open Settings → Apps → App management → LinkToMac — switch Allow auto-launch on, and in Battery usage switch Allow background activity on."
        }
        PermissionKey.CAMERA_MIC ->
            "Open Settings → Apps → LinkToMac → Permissions and allow Camera and Microphone."
        PermissionKey.COMMS_SMS_PHONE ->
            "Open Settings → Apps → LinkToMac → Permissions and allow SMS, Phone and Contacts."
        PermissionKey.FILES ->
            "Open Settings → Apps → LinkToMac → Permissions and allow Photos and videos."
    }

    private fun variantHintFor(key: PermissionKey, oem: Oem): String? = when {
        key == PermissionKey.NOTIFICATIONS_ACCESS && oem == Oem.SAMSUNG ->
            "Some phones put this under Apps → More menu (⋮) → Special access → Device & app notifications."
        key == PermissionKey.NOTIFICATIONS_ACCESS && oem == Oem.XIAOMI ->
            "On HyperOS this lives under Settings → Notifications → Device & app notifications."
        key == PermissionKey.NOTIFICATIONS_ACCESS && oem == Oem.OPPO ->
            "Some phones put this under Security → More security settings."
        key == PermissionKey.ACCESSIBILITY && oem == Oem.SAMSUNG ->
            "The row shows our service name — LinkToMac Remote Control & Mirror."
        key == PermissionKey.BATTERY && oem == Oem.STOCK ->
            "Some phones swallow that prompt — the App battery usage path always works."
        key == PermissionKey.BATTERY && oem == Oem.SAMSUNG ->
            "Quicker path — App info → Battery → Unrestricted."
        key == PermissionKey.BATTERY && oem == Oem.XIAOMI ->
            "HyperOS also offers Settings → Apps → Permissions → Background autostart."
        else -> null
    }

    /** Assembled copy for a journey step (pure — unit-tested word-for-word). */
    fun stepCopy(key: PermissionKey, oem: Oem, sdkInt: Int): StepCopy = StepCopy(
        why = whyFor(key),
        instruction = instructionFor(key, oem, sdkInt),
        variantHint = variantHintFor(key, oem),
    )

    /** Chip label for the clearly-marked optional steps, null for required ones. */
    fun optionalChipLabel(key: PermissionKey): String? = when (key) {
        PermissionKey.CAMERA_MIC -> "Optional — for webcam & calls features"
        PermissionKey.COMMS_SMS_PHONE -> "Optional — for calls & messages features"
        PermissionKey.FILES -> "Optional — for file & photo features"
        else -> null
    }
}
