package com.linktomac.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * StatusCatalog is the single source of truth for user-visible status text.
 * These tests enforce the CONTRACT:
 *
 *  1. Every catalog constant is user-safe (no jargon, no IPs/ports, no
 *     exception text — the no-leak patterns below).
 *  2. friendlyStatus is TOTAL: every input — catalog constants, legacy raw
 *     shapes, hostile garbage — maps into the closed [StatusCatalog.all]
 *     vocabulary. There is no else-passthrough.
 *  3. USB truth per docs/design/ANDROID_SETTINGS_MATRIX.md §4 — the RSA
 *     prompt ("Allow USB debugging?"), the Developer-options path, and the
 *     Mac-side bridge dependency are all reflected honestly.
 */
class StatusCatalogTest {

    // ---- leak patterns that must NEVER appear in a user-visible line ----
    private val leakPatterns = listOf(
        Regex(":"),                                                    // nothing URL/port-shaped
        Regex("/"),                                                    // no paths or and/or
        Regex("""\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}"""),               // IPv4
        Regex("""\d{4,}"""),                                           // port-like digit runs
        Regex("relay", RegexOption.IGNORE_CASE),                       // jargon → "the internet"
        Regex("adb", RegexOption.IGNORE_CASE),
        Regex("nsd", RegexOption.IGNORE_CASE),
        Regex("pinggy", RegexOption.IGNORE_CASE),
        Regex("exception", RegexOption.IGNORE_CASE),
        Regex("ECONN"),                                                 // errno tokens are uppercase; prose says "reconnecting"
        Regex("http", RegexOption.IGNORE_CASE),
    )

    private fun assertUserSafe(text: String) {
        for (p in leakPatterns) {
            assertFalse("Leak ${p.pattern} in \"$text\"", p.containsMatchIn(text))
        }
    }

    // ---- corpus: every raw shape the service layer ever emitted, plus
    //      hostile/future inputs the mapping has never seen ----------------
    private val leakyRaws = listOf(
        // Legacy raw exceptions (the pre-catalog leaks).
        "Connection failed: failed to connect to /192.168.1.66:54921",
        "Connection failed: failed to connect to /127.0.0.1:54921",
        "Connection failed: failed to connect to /ekxys-103-4-221-29.run.pinggy-free.link:38291",
        "failed to connect to /10.0.0.7 (port 54921) from /10.0.0.2:40404 after 5000ms: " +
            "isConnected failed: ECONNREFUSED (Connection refused)",
        "connect timed out",
        "java.net.SocketTimeoutException: Read timed out",
        "Unable to resolve host \"a.pinggy.io\": No address associated with hostname",
        "No route to host",
        "Relay video failed: EHOSTUNREACH (No route to host)",
        "Relay video failed: null",
        "Could not send the SMS — cdma sms service unavailable 3",
        // Legacy dynamic statuses with embedded hosts/ports/filenames.
        "Connecting to 192.168.1.66:54921...",
        "Reconnecting to 203.0.113.9:54921...",
        "Waiting for Mac (127.0.0.1)...",
        "Connected (Remote Relay • a.pinggy.io)",
        "Connected (USB • 127.0.0.1)",
        "Connected (Local Wi-Fi • 192.168.1.10)",
        "Paired with Udbhav's MacBook Pro 2",
        "Cannot save 'invoice:final.pdf' — storage unavailable",
        "Cannot send '/storage/emulated/0/Download/secret.jpg' — file not found on the phone",
        // Legacy screen-layer raws.
        "Screen capture setup failed — relay video is off",
        "QR code had no host — scan the code shown in the LinkToMac Mac app",
        "Remote control is off — open the app and tap Fix next to Accessibility",
        "Webcam unavailable — grant Camera permission in the LinkToMac app",
        "Contacts permission missing — enable it in the app to sync contacts",
        "Call control needs the Phone permission — enable it in the app",
        // Hostile / unknown / future shapes.
        "Exception: java.lang.RuntimeException ECONNREFUSED adb NSD relay 192.168.1.1:8080",
        "host 203.0.113.9 port 8080 refused relay adb NSD \uD83E\uDD16\uD83D\uDCA5",
        "",
        "   ",
        "completely unknown future status string",
        "x".repeat(5000),
        "\uD83C\uDF7B\uD83C\uDF81\uD83C\uDF8A"
    )

    // ------------------------------------------------------------------
    // 1. Catalog constants are user-safe.
    // ------------------------------------------------------------------

    @Test
    fun everyCatalogConstantIsUserSafe() {
        for (constant in StatusCatalog.all) {
            assertUserSafe(constant)
        }
    }

    @Test
    fun everyCatalogConstantIsDistinct() {
        val all = StatusCatalog.all
        assertEquals("Duplicate constant values found", all.size, all.toSet().size)
    }

    @Test
    fun friendlyStatusPassesEveryConstantThroughUnchanged() {
        // Guards the exact-match when-branch: if a constant is missing from
        // it, the pattern fallback would alter it and this test fails.
        for (constant in StatusCatalog.all) {
            assertEquals(constant, StatusCatalog.friendlyStatus(constant))
        }
    }

    // ------------------------------------------------------------------
    // 2. friendlyStatus is TOTAL — closed vocabulary, zero passthrough.
    // ------------------------------------------------------------------

    @Test
    fun friendlyStatusMapsEverythingIntoCatalogVocabulary() {
        val inputs = leakyRaws + StatusCatalog.all
        for (raw in inputs) {
            val out = StatusCatalog.friendlyStatus(raw)
            assertTrue(
                "friendlyStatus(\"$raw\") produced non-catalog output \"$out\"",
                StatusCatalog.all.contains(out)
            )
        }
    }

    @Test
    fun friendlyStatusOutputNeverLeaks() {
        val inputs = leakyRaws + StatusCatalog.all
        for (raw in inputs) {
            assertUserSafe(StatusCatalog.friendlyStatus(raw))
        }
    }

    @Test
    fun unknownInputCollapsesToSafeGenericNotRawPassthrough() {
        assertEquals(
            StatusCatalog.S.INTERRUPTED,
            StatusCatalog.friendlyStatus("completely unknown future status string")
        )
        assertEquals(StatusCatalog.S.INTERRUPTED, StatusCatalog.friendlyStatus(""))
        assertEquals(StatusCatalog.S.INTERRUPTED, StatusCatalog.friendlyStatus("   "))
        // A recognizable refused shape (no parseable host) maps to the honest
        // "couldn't reach" line, not to raw passthrough.
        assertEquals(
            StatusCatalog.S.FAIL_GENERIC,
            StatusCatalog.friendlyStatus("Exception: ECONNREFUSED 192.168.1.1:8080")
        )
        // Truly unknown text collapses to the generic interrupted line.
        assertEquals(
            StatusCatalog.S.INTERRUPTED,
            StatusCatalog.friendlyStatus("garbage with no failure shape \uD83D\uDCA5")
        )
    }

    // ------------------------------------------------------------------
    // 3. Specific raw → friendly mappings.
    // ------------------------------------------------------------------

    @Test
    fun legacyConnectionFailuresMapByFailedTarget() {
        // USB loopback failure → the cable line (with USB debugging truth).
        assertEquals(
            StatusCatalog.S.FAIL_USB,
            StatusCatalog.friendlyStatus(
                "Connection failed: failed to connect to /127.0.0.1:54921"
            )
        )
        // LAN failure → the Wi-Fi line.
        assertEquals(
            StatusCatalog.S.FAIL_WIFI,
            StatusCatalog.friendlyStatus(
                "Connection failed: failed to connect to /192.168.1.66:54921"
            )
        )
        // Internet (relay) failure → the internet line, "relay" never shown.
        assertEquals(
            StatusCatalog.S.FAIL_INTERNET,
            StatusCatalog.friendlyStatus(
                "Connection failed: failed to connect to /ekxys-103-4-221-29.run.pinggy-free.link:38291"
            )
        )
        // No parseable host → generic.
        assertEquals(
            StatusCatalog.S.FAIL_GENERIC,
            StatusCatalog.friendlyStatus("Connection failed: boom")
        )
    }

    @Test
    fun legacyExceptionShapesMapToOneLineEach() {
        assertEquals(
            StatusCatalog.S.FAIL_LOOKUP,
            StatusCatalog.friendlyStatus("Unable to resolve host \"a.pinggy.io\": No address associated with hostname")
        )
        assertEquals(
            StatusCatalog.S.FAIL_SLOW,
            StatusCatalog.friendlyStatus("java.net.SocketTimeoutException: Read timed out")
        )
        assertEquals(
            StatusCatalog.S.FAIL_WIFI,
            StatusCatalog.friendlyStatus("Connection failed: No route to host")
        )
        assertEquals(
            StatusCatalog.S.FAIL_USB,
            StatusCatalog.friendlyStatus("Connection failed: failed to connect to /127.0.0.1 (port 54921) after 5000ms: ECONNREFUSED (Connection refused)")
        )
    }

    @Test
    fun legacyLifecycleStatusesMapToHonestLines() {
        assertEquals(StatusCatalog.S.DISCONNECTED, StatusCatalog.friendlyStatus("Disconnected"))
        assertEquals(StatusCatalog.S.CONNECTING, StatusCatalog.friendlyStatus("Connecting to 192.168.1.66:54921..."))
        assertEquals(StatusCatalog.S.RECONNECTING, StatusCatalog.friendlyStatus("Reconnecting to 203.0.113.9:54921..."))
        assertEquals(StatusCatalog.S.WAITING_MAC, StatusCatalog.friendlyStatus("Waiting for Mac (127.0.0.1)..."))
        assertEquals(
            StatusCatalog.S.WAITING_APPROVAL,
            StatusCatalog.friendlyStatus("Waiting for approval on your Mac…")
        )
        assertEquals(
            StatusCatalog.S.CONNECTION_LOST,
            StatusCatalog.friendlyStatus("Connection lost — reconnecting…")
        )
        assertEquals(
            StatusCatalog.S.PAIRED,
            StatusCatalog.friendlyStatus("Paired with Udbhav's MacBook Pro 2")
        )
        assertEquals(
            StatusCatalog.S.CABLE_DETECTED,
            StatusCatalog.friendlyStatus("Cable detected — connecting over USB…")
        )
    }

    @Test
    fun legacyConnectedShapesMapByTransport() {
        assertEquals(
            StatusCatalog.S.CONNECTED_INTERNET,
            StatusCatalog.friendlyStatus("Connected (Remote Relay • a.pinggy.io)")
        )
        assertEquals(
            StatusCatalog.S.CONNECTED_USB,
            StatusCatalog.friendlyStatus("Connected (USB • 127.0.0.1)")
        )
        assertEquals(
            StatusCatalog.S.CONNECTED_WIFI,
            StatusCatalog.friendlyStatus("Connected (Local Wi-Fi • 192.168.1.10)")
        )
    }

    @Test
    fun legacyTransferAndPermissionRawsMapToCatalogNudges() {
        assertEquals(StatusCatalog.S.SAVE_FAILED, StatusCatalog.friendlyStatus("Cannot save 'x.pdf' — storage unavailable"))
        assertEquals(StatusCatalog.S.FILE_NOT_FOUND, StatusCatalog.friendlyStatus("Cannot send '/sdcard/0/a.jpg' — file not found on the phone"))
        assertEquals(StatusCatalog.S.CONTENT_READ_FAILED, StatusCatalog.friendlyStatus("Could not read the shared content — transfer aborted"))
        assertEquals(StatusCatalog.S.TRANSFER_FAILED, StatusCatalog.friendlyStatus("File transfer failed — storage unavailable"))
        assertEquals(StatusCatalog.S.WEBCAM_START_FAILED, StatusCatalog.friendlyStatus("Webcam stream failed to start — retry from the Mac"))
        assertEquals(StatusCatalog.S.PERMISSION_CAMERA, StatusCatalog.friendlyStatus("Webcam unavailable — grant Camera permission in the LinkToMac app"))
        assertEquals(StatusCatalog.S.PERMISSION_MIC, StatusCatalog.friendlyStatus("Mic streaming needs Microphone permission — enable it in the LinkToMac app"))
        assertEquals(StatusCatalog.S.MIC_UNAVAILABLE, StatusCatalog.friendlyStatus("Microphone unavailable for streaming"))
        assertEquals(
            StatusCatalog.S.PERMISSION_ACCESSIBILITY,
            StatusCatalog.friendlyStatus("Remote control is off — open the app and tap Fix next to Accessibility")
        )
        assertEquals(
            StatusCatalog.S.PERMISSION_CONTACTS,
            StatusCatalog.friendlyStatus("Contacts permission missing — enable it in the app to sync contacts")
        )
        assertEquals(
            StatusCatalog.S.PERMISSION_SMS,
            StatusCatalog.friendlyStatus("SMS permission missing — enable it in the app to mirror conversations")
        )
        assertEquals(
            StatusCatalog.S.PERMISSION_PHONE,
            StatusCatalog.friendlyStatus("Call control needs the Phone permission — enable it in the app")
        )
        assertEquals(
            StatusCatalog.S.PERMISSION_PHOTOS,
            StatusCatalog.friendlyStatus("Photos permission missing — enable it in the app to browse photos")
        )
        assertEquals(
            StatusCatalog.S.SMS_SEND_FAILED,
            StatusCatalog.friendlyStatus("Could not send the SMS — cdma sms service unavailable")
        )
        assertEquals(
            StatusCatalog.S.QR_UNRECOGNIZED,
            StatusCatalog.friendlyStatus("QR code not recognized — scan the code shown in the LinkToMac Mac app")
        )
        assertEquals(
            StatusCatalog.S.REMOTE_VIDEO_FAILED,
            StatusCatalog.friendlyStatus("Screen capture setup failed — relay video is off")
        )
        assertEquals(
            StatusCatalog.S.REMOTE_VIDEO_FAILED,
            StatusCatalog.friendlyStatus("Relay video failed: network error")
        )
        assertEquals(
            StatusCatalog.S.SCREEN_APPROVAL_NEEDED,
            StatusCatalog.friendlyStatus("Relay screen share needs approval — open LinkToMac on the phone and allow screen capture")
        )
    }

    // ------------------------------------------------------------------
    // 4. Pure mappers the service layer now calls.
    // ------------------------------------------------------------------

    @Test
    fun connectFailureRoutesByHostAndErrorShape() {
        assertEquals(
            StatusCatalog.S.FAIL_USB,
            StatusCatalog.connectFailure(
                "failed to connect to /127.0.0.1:54921: ECONNREFUSED",
                "127.0.0.1",
                StatusCatalog.TRANSPORT_USB
            )
        )
        assertEquals(
            StatusCatalog.S.FAIL_WIFI,
            StatusCatalog.connectFailure("ECONNREFUSED", "192.168.1.66", StatusCatalog.TRANSPORT_WIFI)
        )
        assertEquals(
            StatusCatalog.S.FAIL_INTERNET,
            StatusCatalog.connectFailure("ECONNREFUSED", "a.pinggy.io", StatusCatalog.TRANSPORT_INTERNET)
        )
        assertEquals(
            StatusCatalog.S.FAIL_LOOKUP,
            StatusCatalog.connectFailure("Unable to resolve host", "a.pinggy.io", StatusCatalog.TRANSPORT_INTERNET)
        )
        assertEquals(
            StatusCatalog.S.FAIL_SLOW,
            StatusCatalog.connectFailure("connect timed out", "192.168.1.66", StatusCatalog.TRANSPORT_WIFI)
        )
        assertEquals(
            StatusCatalog.S.FAIL_WIFI,
            StatusCatalog.connectFailure("No route to host", "203.0.113.9", StatusCatalog.TRANSPORT_INTERNET)
        )
        assertEquals(
            StatusCatalog.S.FAIL_GENERIC,
            StatusCatalog.connectFailure("weird future error", "weird-host", "weird-transport")
        )
    }

    @Test
    fun smsFailureMapsCommonSendShapes() {
        assertEquals(
            StatusCatalog.S.PERMISSION_SMS,
            StatusCatalog.smsFailure("SecurityException: require SEND_SMS")
        )
        assertEquals(
            StatusCatalog.S.SMS_RADIO_OFF,
            StatusCatalog.smsFailure("cdma sms service unavailable: radio off")
        )
        assertEquals(
            StatusCatalog.S.SMS_SEND_FAILED,
            StatusCatalog.smsFailure("something new and unmapped")
        )
    }

    @Test
    fun remoteVideoFailureMapsConnectShapesWithoutJargon() {
        assertEquals(
            StatusCatalog.S.REMOTE_VIDEO_UNREACHABLE,
            StatusCatalog.remoteVideoFailure("connect timed out")
        )
        assertEquals(
            StatusCatalog.S.REMOTE_VIDEO_UNREACHABLE,
            StatusCatalog.remoteVideoFailure("failed to connect to /a.pinggy.io:44321")
        )
        assertEquals(
            StatusCatalog.S.REMOTE_VIDEO_FAILED,
            StatusCatalog.remoteVideoFailure("stream ended unexpectedly")
        )
    }

    @Test
    fun transportHelpersTranslateWithoutLeakingJargon() {
        assertEquals(StatusCatalog.S.CONNECTED_USB, StatusCatalog.connectedFor(StatusCatalog.TRANSPORT_USB))
        assertEquals(StatusCatalog.S.CONNECTED_WIFI, StatusCatalog.connectedFor(StatusCatalog.TRANSPORT_WIFI))
        assertEquals(
            StatusCatalog.S.CONNECTED_INTERNET,
            StatusCatalog.connectedFor(StatusCatalog.TRANSPORT_INTERNET)
        )
        assertEquals(StatusCatalog.S.CONNECTED_GENERIC, StatusCatalog.connectedFor("FutureTransport"))

        assertEquals(StatusCatalog.S.NOTIF_CONNECTED_USB, StatusCatalog.connectedNotifFor(StatusCatalog.TRANSPORT_USB))
        assertEquals(
            StatusCatalog.S.NOTIF_CONNECTED_INTERNET,
            StatusCatalog.connectedNotifFor(StatusCatalog.TRANSPORT_INTERNET)
        )

        assertEquals("USB", StatusCatalog.transportLabel(StatusCatalog.TRANSPORT_USB))
        assertEquals("Wi-Fi", StatusCatalog.transportLabel(StatusCatalog.TRANSPORT_WIFI))
        assertEquals("the internet", StatusCatalog.transportLabel(StatusCatalog.TRANSPORT_INTERNET))
        // The wire label never reaches users verbatim.
        assertUserSafe(StatusCatalog.transportLabel(StatusCatalog.TRANSPORT_INTERNET))
    }

    // ------------------------------------------------------------------
    // 5. USB truth (docs/design/ANDROID_SETTINGS_MATRIX.md §4).
    // ------------------------------------------------------------------

    @Test
    fun usbTruthReflectsRsaPromptDeveloperOptionsAndMacDependency() {
        // Matrix §4.3 — the first-plug dialog is literally "Allow USB
        // debugging?" with the "Always allow from this computer" checkbox.
        assertTrue(StatusCatalog.S.USB_RSA_PROMPT.contains("Allow USB debugging?"))
        assertTrue(StatusCatalog.S.USB_RSA_PROMPT.contains("Always allow from this computer"))
        // Matrix §4.2/§7 — Build number seven times, Developer options.
        assertTrue(StatusCatalog.S.USB_SETUP_STEPS.contains("Build number seven times"))
        assertTrue(StatusCatalog.S.USB_SETUP_STEPS.contains("Developer options"))
        assertTrue(StatusCatalog.S.USB_SETUP_STEPS.contains("USB debugging"))
        // The Mac-side bridge dependency, stated without adb jargon.
        assertTrue(StatusCatalog.S.USB_MAC_APP_DEPENDENCY.contains("Mac"))
        assertFalse(StatusCatalog.S.USB_MAC_APP_DEPENDENCY.lowercase().contains("adb"))
        // Doctor-adjacent truth strings.
        assertTrue(StatusCatalog.S.DOCTOR_USB_MISSING.contains("Allow USB debugging?"))
        assertTrue(StatusCatalog.S.DOCTOR_USB_MISSING.contains("Developer options"))
    }

    @Test
    fun usbFailureLineNamesTheRealDialog() {
        assertTrue(StatusCatalog.S.FAIL_USB.contains("USB debugging"))
        assertTrue(StatusCatalog.S.FAIL_USB.contains("Allow"))
    }

    @Test
    fun cableDetectedLineIsHonestAboutUsb() {
        assertTrue(StatusCatalog.S.CABLE_DETECTED.contains("USB"))
        // It must not promise a connected state it does not have yet.
        assertFalse(StatusCatalog.S.CABLE_DETECTED.lowercase().contains("connected over"))
    }

    // ------------------------------------------------------------------
    // 6. No jargon anywhere: sweep every constant for the banned words.
    // ------------------------------------------------------------------

    @Test
    fun catalogNeverSaysRelayAdbOrNsd() {
        for (constant in StatusCatalog.all) {
            for (banned in listOf("relay", "adb", "nsd", "pinggy")) {
                assertFalse(
                    "Constant contains \"$banned\": \"$constant\"",
                    constant.lowercase().contains(banned)
                )
            }
        }
    }

    @Test
    fun permissionNudgesQuoteRealSettingsScreenNames() {
        // Matrix §6.5 — App info (Apps → LinkToMac → Permissions) is the
        // universal fallback that exists on every OEM.
        for (nudge in listOf(
            StatusCatalog.S.PERMISSION_CONTACTS,
            StatusCatalog.S.PERMISSION_SMS,
            StatusCatalog.S.PERMISSION_PHONE,
            StatusCatalog.S.PERMISSION_PHOTOS,
            StatusCatalog.S.PERMISSION_CAMERA,
            StatusCatalog.S.PERMISSION_MIC
        )) {
            assertTrue("Nudge missing Apps → LinkToMac path: \"$nudge\"", nudge.contains("Apps → LinkToMac"))
            assertTrue("Nudge missing Permissions screen: \"$nudge\"", nudge.contains("Permissions"))
        }
        // Matrix §2 — Accessibility uses the literal service label and the
        // "Downloaded apps" category (Android 15 evidence). The label is the
        // renamed one from the manifest ("LinkToMac Remote Control & Mirror")
        // — it must match what the user actually sees on the screen.
        assertTrue(StatusCatalog.S.PERMISSION_ACCESSIBILITY.contains("Accessibility → Downloaded apps"))
        assertTrue(
            StatusCatalog.S.PERMISSION_ACCESSIBILITY.contains(SettingsIntents.ACCESSIBILITY_SERVICE_LABEL)
        )
        assertFalse(StatusCatalog.S.PERMISSION_ACCESSIBILITY.contains("Wireless Touch"))
    }
}
