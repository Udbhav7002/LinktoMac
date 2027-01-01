package com.linktomac.android

/**
 * StatusCatalog — the SINGLE SOURCE OF TRUTH for every user-visible status
 * the Android service layer can emit, plus the total raw→friendly mapping
 * the UI uses for display.
 *
 * WHY THIS EXISTS
 * The customers are non-technical. A status line must never leak jargon
 * (IPs, ports, hostnames, "relay", "NSD", "adb", raw exception text) and
 * must never promise something untrue. Before this catalog, raw exception
 * strings flowed from the service layer to the screen and were cleaned up
 * ad-hoc in the UI; the unknown-shape fallback leaked raw text.
 *
 * CONTRACT
 *  1. The service layer (LinkConnectionService, SmsContactsCallBridge,
 *     FilePhotosBridge, ScreenCameraStreamer, LinkNotificationService) sets
 *     [S] constants only — never an interpolated IP/port/exception.
 *  2. The screen calls [StatusCatalog.friendlyStatus] for display. It is
 *     TOTAL: every input maps to a member of [S] vocabulary. Unknown inputs
 *     collapse to [S.INTERRUPTED], never to raw passthrough.
 *  3. [S] and the mapping functions are pure Kotlin — no Android imports —
 *     so the whole catalog is unit-testable (StatusCatalogTest).
 *
 * STYLE RULES (enforced by StatusCatalogTest, verified wording per
 * docs/design/ANDROID_SETTINGS_MATRIX.md §7 and docs/design/APPLE_TOKENS.md
 * voice/tone):
 *  - no ':' or '/' (sentence rhythm, and nothing that reads like a URL),
 *  - no digits that look like IPs or ports (spell numbers out),
 *  - no "relay" (say "the internet"), no "adb", no "NSD",
 *  - no exception keywords — failures are mapped to one friendly line per
 *    shape (unreachable / timeout / refused / no route / DNS),
 *  - permission nudges quote the real Settings screen names ("Apps →
 *    LinkToMac → Permissions", "Accessibility → Downloaded apps", the
 *    literal "Allow USB debugging?" dialog).
 */
object StatusCatalog {

    // Wire-level transport labels. DO NOT change these values — they are sent
    // in STATUS_UPDATE payloads and parsed by the Mac. User-facing copies go
    // through [transportLabel].
    const val TRANSPORT_USB = "USB"
    const val TRANSPORT_WIFI = "Local Wi-Fi"
    const val TRANSPORT_INTERNET = "Remote Relay"

    /**
     * Every user-visible status string. Grouped by feature. All values are
     * safe for display by construction (see the class KDoc) — add a constant
     * here instead of interpolating dynamic data into a status.
     */
    object S {
        // ---- Connection lifecycle -------------------------------------
        const val DISCONNECTED = "Not connected"
        const val CONNECTING = "Connecting to your Mac…"
        const val RECONNECTING = "Reconnecting to your Mac…"
        const val CONNECTION_LOST = "Connection lost — reconnecting automatically…"
        const val WAITING_APPROVAL = "Waiting for your Mac to approve the pairing…"
        const val WAITING_MAC = "Waiting for your Mac…"
        const val CONNECTED_USB = "Connected over USB"
        const val CONNECTED_WIFI = "Connected over Wi-Fi"
        const val CONNECTED_INTERNET = "Connected over the internet"
        const val CONNECTED_GENERIC = "Connected to your Mac"
        const val PAIRED = "Paired with your Mac"
        const val CABLE_DETECTED = "Cable detected — connecting over USB…"
        const val INTERRUPTED = "Something interrupted the connection — reconnecting…"

        // ---- Connection failures (one friendly line per shape) --------
        const val FAIL_USB =
            "Couldn't reach your Mac over the cable. Keep it plugged in, make sure USB debugging is on, and tap Allow if the phone asks about USB debugging."
        const val FAIL_WIFI =
            "Couldn't reach your Mac on Wi-Fi. Keep LinkToMac open on the Mac and make sure both devices are on the same Wi-Fi."
        const val FAIL_INTERNET =
            "Couldn't reach your Mac over the internet. Check this phone's connection, then scan the QR code on the Mac again."
        const val FAIL_LOOKUP =
            "Couldn't find your Mac. Scan the QR code shown in the LinkToMac Mac app."
        const val FAIL_SLOW =
            "Your Mac didn't answer in time — it may be asleep or busy. Trying again…"
        const val FAIL_GENERIC =
            "Couldn't reach your Mac. Keep LinkToMac open on the Mac, then try USB or the QR code again."

        // ---- File & content transfers ---------------------------------
        const val SAVE_FAILED =
            "Couldn't save the incoming file — the phone's storage is unavailable"
        const val TRANSFER_FAILED =
            "A file transfer was interrupted — the phone's storage is unavailable"
        const val FILE_NOT_FOUND =
            "That file isn't on the phone anymore — it may have been moved or deleted"
        const val CONTENT_READ_FAILED =
            "The phone couldn't read that content — the transfer stopped"

        // ---- Permission nudges (real screen names, matrix §5–§7) ------
        // Runtime permission groups live under App info → Permissions (the
        // universal fallback path verified on every OEM).
        const val PERMISSION_CONTACTS =
            "Turn on Contacts access for LinkToMac in Settings — Apps → LinkToMac → Permissions"
        const val PERMISSION_SMS =
            "Turn on SMS access for LinkToMac in Settings — Apps → LinkToMac → Permissions"
        const val PERMISSION_PHONE =
            "Turn on Phone access for LinkToMac in Settings — Apps → LinkToMac → Permissions"
        const val PERMISSION_PHOTOS =
            "Turn on Photos & videos access for LinkToMac in Settings — Apps → LinkToMac → Permissions"
        const val PERMISSION_CAMERA =
            "Turn on Camera access for LinkToMac in Settings — Apps → LinkToMac → Permissions"
        const val PERMISSION_MIC =
            "Turn on Microphone access for LinkToMac in Settings — Apps → LinkToMac → Permissions"
        const val PERMISSION_NOTIFICATIONS =
            "Turn on Notifications access for LinkToMac in Settings — Apps → LinkToMac → Notifications"
        // Accessibility is NOT a runtime permission — it lives on its own
        // screen with the literal service label (matrix §2, evidence
        // avd_accessibility_service_detail.png). The label matches the
        // manifest (renamed to "LinkToMac Remote Control & Mirror").
        const val PERMISSION_ACCESSIBILITY =
            "Remote control is off — open Settings → Accessibility → Downloaded apps and turn on the LinkToMac Remote Control & Mirror"

        // ---- SMS sending ----------------------------------------------
        const val SMS_SEND_FAILED = "The message couldn't be sent — try again from the Mac"
        const val SMS_RADIO_OFF =
            "The message couldn't be sent — the phone's mobile network is off or unavailable"

        // ---- Camera / microphone / screen streaming -------------------
        const val WEBCAM_START_FAILED = "The camera couldn't start — try again from the Mac"
        const val MIC_UNAVAILABLE = "The microphone couldn't start — try again from the Mac"
        const val REMOTE_VIDEO_UNREACHABLE =
            "The internet video link didn't connect — check this phone's connection"
        const val REMOTE_VIDEO_FAILED =
            "Screen sharing over the internet stopped — try again from the Mac"
        const val SCREEN_APPROVAL_NEEDED =
            "Screen sharing needs permission — open LinkToMac on the phone and allow the screen capture prompt"

        // ---- QR pairing ------------------------------------------------
        const val QR_UNRECOGNIZED =
            "That QR code wasn't recognized — scan the code shown in the LinkToMac Mac app"

        // ---- Media metadata defaults (surfaced on the Mac UI) ----------
        const val MEDIA_NOTHING_PLAYING = "Nothing Playing"
        const val MEDIA_PLAYING_FALLBACK = "Playing Media"
        const val MEDIA_UNKNOWN_ARTIST = "Android Media"

        // ---- Foreground-service notification strings ------------------
        const val NOTIF_TITLE = "LinkToMac Companion"
        const val NOTIF_CHANNEL_NAME = "LinkToMac Connection"
        const val NOTIF_READY = "LinkToMac is ready — waiting for your Mac"
        const val NOTIF_WAITING_APPROVAL = "Waiting for your Mac to approve the pairing"
        const val NOTIF_CONNECTED_USB = "Connected to your Mac over USB"
        const val NOTIF_CONNECTED_WIFI = "Connected to your Mac over Wi-Fi"
        const val NOTIF_CONNECTED_INTERNET = "Connected to your Mac over the internet"
        const val NOTIF_CONNECTED_GENERIC = "LinkToMac connected to your Mac"
        const val NOTIF_DISCONNECTED = "LinkToMac disconnected"
        const val NOTIF_ACTIVE = "LinkToMac is active"
        const val NOTIF_STREAMING = "LinkToMac is streaming"

        // ---- USB truth (matrix §4.2–§4.3) ------------------------------
        // The bridge the phone dials over USB is prepared by the Mac app, and
        // the FIRST plug always raises the system "Allow USB debugging?"
        // dialog. These are the honest strings for the USB journey.
        const val USB_RSA_PROMPT =
            "The first time you plug in, the phone shows “Allow USB debugging?” — tick “Always allow from this computer” and tap Allow."
        const val USB_SETUP_STEPS =
            "One-time setup — open Settings → About phone, tap Build number seven times, then turn on USB debugging in Developer options."
        const val USB_MAC_APP_DEPENDENCY =
            "Keep the LinkToMac app open on the Mac — it prepares the USB connection while the cable is plugged in."

        // ---- Connection-check (doctor) truth strings -------------------
        const val DOCTOR_USB_OK =
            "Cable + USB debugging detected — connecting over USB will work"
        const val DOCTOR_USB_MISSING =
            "No cable bridge yet — keep the LinkToMac app open on the Mac, plug the cable in, turn on USB debugging in Developer options, and tap Allow on the Allow USB debugging? prompt the first time"

        // ---- Restricted-setting popup (matrix §0.3, sideloaded apps) ---
        const val RESTRICTED_SETTING_HINT =
            "Android blocked this for sideloaded apps — open Settings → Apps → LinkToMac, tap the More menu (⋮), then Allow restricted settings"

        // ---- Pairing / account rejection messages ----------------------
        const val PAIR_ACCOUNT_MISMATCH =
            "Sign in with the same Google account on your Mac and phone to pair."
        const val PAIR_MAC_NOT_READY =
            "Finish signing in on your Mac first, then tap Pair."
        const val PAIR_COOLDOWN =
            "Pairing was recently declined on your Mac. Try again in a few minutes."
        const val PAIR_DECLINED =
            "Pairing request was declined on your Mac."
        const val HELLO_ACCOUNT_MISMATCH =
            "This Mac is signed in to a different Google account."
        const val HELLO_TOKEN_MISMATCH =
            "This Mac doesn't match the saved pairing. Pair it again with its QR code."
    }

    /** The closed display vocabulary — every friendlyStatus output is in here. */
    val all: List<String> = listOf(
        S.DISCONNECTED, S.CONNECTING, S.RECONNECTING, S.CONNECTION_LOST,
        S.WAITING_APPROVAL, S.WAITING_MAC,
        S.CONNECTED_USB, S.CONNECTED_WIFI, S.CONNECTED_INTERNET, S.CONNECTED_GENERIC,
        S.PAIRED, S.CABLE_DETECTED, S.INTERRUPTED,
        S.FAIL_USB, S.FAIL_WIFI, S.FAIL_INTERNET, S.FAIL_LOOKUP, S.FAIL_SLOW, S.FAIL_GENERIC,
        S.SAVE_FAILED, S.TRANSFER_FAILED, S.FILE_NOT_FOUND, S.CONTENT_READ_FAILED,
        S.PERMISSION_CONTACTS, S.PERMISSION_SMS, S.PERMISSION_PHONE, S.PERMISSION_PHOTOS,
        S.PERMISSION_CAMERA, S.PERMISSION_MIC, S.PERMISSION_NOTIFICATIONS,
        S.PERMISSION_ACCESSIBILITY,
        S.SMS_SEND_FAILED, S.SMS_RADIO_OFF,
        S.WEBCAM_START_FAILED, S.MIC_UNAVAILABLE,
        S.REMOTE_VIDEO_UNREACHABLE, S.REMOTE_VIDEO_FAILED, S.SCREEN_APPROVAL_NEEDED,
        S.QR_UNRECOGNIZED,
        S.MEDIA_NOTHING_PLAYING, S.MEDIA_PLAYING_FALLBACK, S.MEDIA_UNKNOWN_ARTIST,
        S.NOTIF_TITLE, S.NOTIF_CHANNEL_NAME, S.NOTIF_READY, S.NOTIF_WAITING_APPROVAL,
        S.NOTIF_CONNECTED_USB, S.NOTIF_CONNECTED_WIFI, S.NOTIF_CONNECTED_INTERNET,
        S.NOTIF_CONNECTED_GENERIC, S.NOTIF_DISCONNECTED, S.NOTIF_ACTIVE, S.NOTIF_STREAMING,
        S.USB_RSA_PROMPT, S.USB_SETUP_STEPS, S.USB_MAC_APP_DEPENDENCY,
        S.DOCTOR_USB_OK, S.DOCTOR_USB_MISSING, S.RESTRICTED_SETTING_HINT,
        S.PAIR_ACCOUNT_MISMATCH, S.PAIR_MAC_NOT_READY, S.PAIR_COOLDOWN,
        S.PAIR_DECLINED, S.HELLO_ACCOUNT_MISMATCH, S.HELLO_TOKEN_MISMATCH
    )

    // ------------------------------------------------------------------
    // Total raw → friendly mapping (the screen calls THIS for display).
    // ------------------------------------------------------------------

    /**
     * Maps ANY raw status string to a safe, honest, jargon-free line.
     *
     * Total: no else-passthrough. Exact [S] constants pass through (they are
     * safe by construction); legacy/dynamic shapes (older builds, the screen
     * layer's own pre-catalog strings, interpolated hosts and raw exceptions)
     * are mapped by pattern; everything else — including hostile garbage —
     * collapses to [S.INTERRUPTED].
     */
    fun friendlyStatus(raw: String): String {
        if (raw.isBlank()) return S.INTERRUPTED

        // Exact constants are already safe — pass through unchanged.
        when (raw) {
            S.DISCONNECTED, S.CONNECTING, S.RECONNECTING, S.CONNECTION_LOST,
            S.WAITING_APPROVAL, S.WAITING_MAC,
            S.CONNECTED_USB, S.CONNECTED_WIFI, S.CONNECTED_INTERNET, S.CONNECTED_GENERIC,
            S.PAIRED, S.CABLE_DETECTED, S.INTERRUPTED,
            S.FAIL_USB, S.FAIL_WIFI, S.FAIL_INTERNET, S.FAIL_LOOKUP, S.FAIL_SLOW, S.FAIL_GENERIC,
            S.SAVE_FAILED, S.TRANSFER_FAILED, S.FILE_NOT_FOUND, S.CONTENT_READ_FAILED,
            S.PERMISSION_CONTACTS, S.PERMISSION_SMS, S.PERMISSION_PHONE, S.PERMISSION_PHOTOS,
            S.PERMISSION_CAMERA, S.PERMISSION_MIC, S.PERMISSION_NOTIFICATIONS,
            S.PERMISSION_ACCESSIBILITY,
            S.SMS_SEND_FAILED, S.SMS_RADIO_OFF,
            S.WEBCAM_START_FAILED, S.MIC_UNAVAILABLE,
            S.REMOTE_VIDEO_UNREACHABLE, S.REMOTE_VIDEO_FAILED, S.SCREEN_APPROVAL_NEEDED,
            S.QR_UNRECOGNIZED,
            S.MEDIA_NOTHING_PLAYING, S.MEDIA_PLAYING_FALLBACK, S.MEDIA_UNKNOWN_ARTIST,
            S.NOTIF_TITLE, S.NOTIF_CHANNEL_NAME, S.NOTIF_READY, S.NOTIF_WAITING_APPROVAL,
            S.NOTIF_CONNECTED_USB, S.NOTIF_CONNECTED_WIFI, S.NOTIF_CONNECTED_INTERNET,
            S.NOTIF_CONNECTED_GENERIC, S.NOTIF_DISCONNECTED, S.NOTIF_ACTIVE, S.NOTIF_STREAMING,
            S.USB_RSA_PROMPT, S.USB_SETUP_STEPS, S.USB_MAC_APP_DEPENDENCY,
            S.DOCTOR_USB_OK, S.DOCTOR_USB_MISSING, S.RESTRICTED_SETTING_HINT,
            S.PAIR_ACCOUNT_MISMATCH, S.PAIR_MAC_NOT_READY, S.PAIR_COOLDOWN,
            S.PAIR_DECLINED, S.HELLO_ACCOUNT_MISMATCH, S.HELLO_TOKEN_MISMATCH
            -> return raw
        }

        // Legacy + dynamic shapes (pre-catalog raws still in flight).
        // Order matters: specific prefixes first, exception-shape sweeps last.
        return when {
            // Lifecycle prefixes (legacy interpolated raws).
            raw.startsWith("Connected") -> when {
                raw.contains("USB") -> S.CONNECTED_USB
                raw.contains("Remote Relay") -> S.CONNECTED_INTERNET
                else -> S.CONNECTED_WIFI
            }
            raw.startsWith("Connecting to") -> S.CONNECTING
            raw.startsWith("Reconnecting to") -> S.RECONNECTING
            raw.startsWith("Waiting for approval") -> S.WAITING_APPROVAL
            raw.startsWith("Waiting for Mac") -> S.WAITING_MAC
            raw.startsWith("Connection lost") -> S.CONNECTION_LOST
            raw.startsWith("Paired with") -> S.PAIRED
            raw.startsWith("Cable detected") -> S.CABLE_DETECTED
            raw == "Disconnected" -> S.DISCONNECTED

            // Pre-catalog strings owned by the screen layer, mapped until the
            // screen rebuild adopts this catalog. These come BEFORE the
            // exception-shape sweeps so e.g. "Relay video failed: … No route
            // to host" names the video link, not Wi-Fi.
            raw.startsWith("QR code") -> S.QR_UNRECOGNIZED
            raw.startsWith("Screen capture setup failed") -> S.REMOTE_VIDEO_FAILED
            raw.startsWith("Relay video failed") -> S.REMOTE_VIDEO_FAILED
            raw.startsWith("Relay screen share") -> S.SCREEN_APPROVAL_NEEDED

            // Connection failures with raw exception text — one line per shape.
            raw.contains("Unable to resolve host", ignoreCase = true) ||
                raw.contains("UnknownHostException", ignoreCase = true) -> S.FAIL_LOOKUP
            raw.contains("SocketTimeoutException", ignoreCase = true) ||
                raw.contains("timed out", ignoreCase = true) ||
                raw.contains("timeout", ignoreCase = true) -> S.FAIL_SLOW
            raw.contains("No route to host", ignoreCase = true) ||
                raw.contains("network is unreachable", ignoreCase = true) ||
                raw.contains("EHOSTUNREACH", ignoreCase = true) ||
                raw.contains("ENETUNREACH", ignoreCase = true) -> S.FAIL_WIFI
            raw.startsWith("Connection failed") ||
                raw.contains("ECONNREFUSED", ignoreCase = true) ||
                raw.contains("failed to connect to", ignoreCase = true) ->
                legacyRefusalTarget(raw)
            raw.contains("Connection reset", ignoreCase = true) ||
                raw.contains("ECONNRESET", ignoreCase = true) ||
                raw.contains("broken pipe", ignoreCase = true) ||
                raw.contains("Software caused connection abort", ignoreCase = true) ||
                raw.contains("EOFException", ignoreCase = true) ||
                raw.contains("Stream is closed", ignoreCase = true) -> S.INTERRUPTED

            // Pre-catalog service-layer raws (older builds still in flight):
            // transfer, permission-nudge and SMS-send shapes.
            raw.startsWith("Cannot save") -> S.SAVE_FAILED
            raw.startsWith("Cannot send") -> S.FILE_NOT_FOUND
            raw.startsWith("Could not read the shared content") -> S.CONTENT_READ_FAILED
            raw.startsWith("File transfer failed") -> S.TRANSFER_FAILED
            raw.startsWith("Webcam stream failed") -> S.WEBCAM_START_FAILED
            raw.startsWith("Webcam unavailable") -> S.PERMISSION_CAMERA
            raw.startsWith("Mic streaming needs") -> S.PERMISSION_MIC
            raw.startsWith("Microphone unavailable") -> S.MIC_UNAVAILABLE
            raw.startsWith("Remote control is off") -> S.PERMISSION_ACCESSIBILITY
            raw.startsWith("Contacts permission missing") -> S.PERMISSION_CONTACTS
            raw.startsWith("SMS permission missing") -> S.PERMISSION_SMS
            raw.startsWith("Call control needs") -> S.PERMISSION_PHONE
            raw.startsWith("Photos permission missing") -> S.PERMISSION_PHOTOS
            raw.startsWith("Could not send the SMS") -> S.SMS_SEND_FAILED

            // EVERYTHING else — unknown, hostile, or future raw text —
            // collapses to the safe generic line. NEVER pass through.
            else -> S.INTERRUPTED
        }
    }

    /** Extracts the failed host from legacy raw exception text and routes it. */
    private fun legacyRefusalTarget(raw: String): String {
        val host = Regex("failed to connect to /([^ ]+)")
            .find(raw)?.groupValues?.get(1)
            ?.substringBefore(" ")
            ?.substringBefore("(")
            ?.substringBeforeLast(':')
        return when {
            host != null && ReconnectPlanner.isLoopback(host) -> S.FAIL_USB
            host != null && ReconnectPlanner.isLocalLanHost(host) -> S.FAIL_WIFI
            host != null -> S.FAIL_INTERNET
            else -> S.FAIL_GENERIC
        }
    }

    // ------------------------------------------------------------------
    // Pure helpers the service layer uses INSTEAD of interpolating data.
    // ------------------------------------------------------------------

    /**
     * The honest "connect failed" status for a dial that threw. Pure — takes
     * the raw error text, the dialed host, and the wire transport label, and
     * returns one friendly line per failure shape (matrix truth: refused /
     * timeout / no route / DNS / unreachable).
     */
    fun connectFailure(rawError: String, host: String, transport: String): String {
        val err = rawError.lowercase()
        return when {
            err.contains("unknownhostexception") || err.contains("unable to resolve") ->
                S.FAIL_LOOKUP
            ReconnectPlanner.isLoopback(host) -> S.FAIL_USB
            err.contains("sockettimeout") || err.contains("timed out") ||
                err.contains("timeout") -> S.FAIL_SLOW
            err.contains("no route to host") || err.contains("network is unreachable") ||
                err.contains("ehostunreach") || err.contains("enetunreach") -> S.FAIL_WIFI
            ReconnectPlanner.isLocalLanHost(host) -> S.FAIL_WIFI
            transport == TRANSPORT_INTERNET -> S.FAIL_INTERNET
            transport == TRANSPORT_WIFI -> S.FAIL_WIFI
            else -> S.FAIL_GENERIC
        }
    }

    /** The honest "SMS send failed" status (maps the common send shapes). */
    fun smsFailure(rawError: String): String {
        val err = rawError.lowercase()
        return when {
            err.contains("securityexception") || err.contains("permission") -> S.PERMISSION_SMS
            err.contains("radio") || err.contains("network") || err.contains("modem") ||
                err.contains("no service") || err.contains("airplane") -> S.SMS_RADIO_OFF
            else -> S.SMS_SEND_FAILED
        }
    }

    /** The honest "remote video failed" status (no relay jargon, no raw text). */
    fun remoteVideoFailure(rawError: String): String {
        val err = rawError.lowercase()
        return when {
            err.contains("sockettimeout") || err.contains("timed out") ||
                err.contains("timeout") || err.contains("unknownhost") ||
                err.contains("unable to resolve") || err.contains("refused") ||
                err.contains("unreach") || err.contains("no route") ||
                err.contains("failed to connect") -> S.REMOTE_VIDEO_UNREACHABLE
            else -> S.REMOTE_VIDEO_FAILED
        }
    }

    /** "Connected …" status line for a wire transport label. */
    fun connectedFor(transport: String): String = when (transport) {
        TRANSPORT_USB -> S.CONNECTED_USB
        TRANSPORT_WIFI -> S.CONNECTED_WIFI
        TRANSPORT_INTERNET -> S.CONNECTED_INTERNET
        else -> S.CONNECTED_GENERIC
    }

    /** Foreground-notification text for a wire transport label. */
    fun connectedNotifFor(transport: String): String = when (transport) {
        TRANSPORT_USB -> S.NOTIF_CONNECTED_USB
        TRANSPORT_WIFI -> S.NOTIF_CONNECTED_WIFI
        TRANSPORT_INTERNET -> S.NOTIF_CONNECTED_INTERNET
        else -> S.NOTIF_CONNECTED_GENERIC
    }

    /**
     * User-facing transport label for the wire-level names in
     * [ReconnectPlanner.transportFor]. "Remote Relay" becomes "the internet"
     * — the wire value is unchanged for Mac compatibility.
     */
    fun transportLabel(transport: String): String = when (transport) {
        TRANSPORT_USB -> "USB"
        TRANSPORT_WIFI -> "Wi-Fi"
        TRANSPORT_INTERNET -> "the internet"
        else -> "your Mac"
    }
}
