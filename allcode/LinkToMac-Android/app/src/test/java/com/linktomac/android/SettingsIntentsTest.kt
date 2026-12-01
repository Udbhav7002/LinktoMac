package com.linktomac.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SettingsIntents is the pure, matrix-derived core of the setup journey.
 * These tests enforce docs/design/ANDROID_SETTINGS_MATRIX.md word-for-word:
 *
 *  1. Chains — correct first deep link per key/OEM, every chain ends in the
 *     universal App info fallback, package data URIs follow the app id.
 *  2. No @SystemApi actions anywhere (ACTION_ACCESSIBILITY_DETAILS_SETTINGS
 *     threw on the API 35 emulator — matrix §0.1).
 *  3. OEM detection — case-insensitive, Google/google handled, whole
 *     ColorOS/OxygenOS family branched (matrix §0.2).
 *  4. Copy — quotes the REAL screen names per OEM/version (matrix §7),
 *     uses the renamed accessibility service label, and stays clean of
 *     jargon (no Google/Firebase mentions, no "developer options", no
 *     ':' or '/' per the house voice rules).
 *  5. Journey logic — step ordering by user value and skip-granted.
 */
class SettingsIntentsTest {

    private val allOems = listOf(Oem.STOCK, Oem.SAMSUNG, Oem.XIAOMI, Oem.OPPO)
    private val allKeys = PermissionKey.values().toList()

    // ---- exact verified action strings (matrix §0.1) --------------------
    private val notificationListener = "android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS"
    private val accessibilitySettings = "android.settings.ACCESSIBILITY_SETTINGS"
    private val requestIgnoreBattery = "android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS"
    private val ignoreBatteryList = "android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS"
    private val appInfo = "android.settings.APPLICATION_DETAILS_SETTINGS"

    // ------------------------------------------------------------------
    // 1. Chains per key/OEM.
    // ------------------------------------------------------------------

    @Test
    fun notificationChainStartsAtListenerScreenOnEveryOem() {
        for (oem in allOems) {
            val chain = SettingsIntents.intentSpecsFor(PermissionKey.NOTIFICATIONS_ACCESS, oem)
            assertEquals("$oem first link", notificationListener, chain.first().action)
            assertNull("$oem listener link has no data", chain.first().data)
        }
    }

    @Test
    fun accessibilityChainStartsAtAccessibilityScreenOnEveryOem() {
        for (oem in allOems) {
            val chain = SettingsIntents.intentSpecsFor(PermissionKey.ACCESSIBILITY, oem)
            assertEquals("$oem first link", accessibilitySettings, chain.first().action)
        }
    }

    @Test
    fun batteryChainOpensDirectDialogThenListThenAppInfo() {
        for (oem in allOems) {
            val chain = SettingsIntents.intentSpecsFor(PermissionKey.BATTERY, oem)
            assertEquals("$oem battery chain length", 3, chain.size)
            assertEquals("$oem direct dialog", requestIgnoreBattery, chain[0].action)
            assertEquals(
                "$oem dialog targets our package",
                "package:${SettingsIntents.APP_PACKAGE}",
                chain[0].data
            )
            assertEquals("$oem list screen", ignoreBatteryList, chain[1].action)
            assertEquals("$oem fallback", appInfo, chain[2].action)
        }
    }

    @Test
    fun runtimePermissionKeysHaveNoFakeDeepLinks() {
        // Matrix §5 — runtime grants have no Settings screen; their chain is
        // App info alone (where the per-group toggles live).
        val runtimeKeys = listOf(
            PermissionKey.CAMERA_MIC,
            PermissionKey.COMMS_SMS_PHONE,
            PermissionKey.FILES,
        )
        for (key in runtimeKeys) {
            for (oem in allOems) {
                val chain = SettingsIntents.intentSpecsFor(key, oem)
                assertEquals("$key/$oem chain is App info only", 1, chain.size)
                assertEquals("$key/$oem action", appInfo, chain[0].action)
            }
        }
    }

    @Test
    fun everyChainEndsInUniversalAppInfoFallback() {
        // Matrix §6 — the one deep link that works on every OEM.
        for (key in allKeys) {
            for (oem in allOems) {
                val chain = SettingsIntents.intentSpecsFor(key, oem)
                assertTrue("$key/$oem chain is non-empty", chain.isNotEmpty())
                assertEquals("$key/$oem last link", appInfo, chain.last().action)
                assertTrue(
                    "$key/$oem fallback carries a package URI",
                    chain.last().data?.startsWith("package:") == true
                )
            }
        }
    }

    @Test
    fun packageDataFollowsTheOverride() {
        val chain = SettingsIntents.intentSpecsFor(PermissionKey.BATTERY, Oem.STOCK, "com.example.probe")
        assertEquals("package:com.example.probe", chain[0].data)
        assertEquals("package:com.example.probe", chain.last().data)
        assertEquals("package:com.example.probe", SettingsIntents.appInfoSpec("com.example.probe").data)
        assertEquals(
            "package:${SettingsIntents.APP_PACKAGE}",
            SettingsIntents.appInfoSpec().data
        )
    }

    @Test
    fun chainLengthsMatchTheMatrix() {
        assertEquals(2, SettingsIntents.intentSpecsFor(PermissionKey.NOTIFICATIONS_ACCESS, Oem.STOCK).size)
        assertEquals(2, SettingsIntents.intentSpecsFor(PermissionKey.ACCESSIBILITY, Oem.SAMSUNG).size)
        assertEquals(3, SettingsIntents.intentSpecsFor(PermissionKey.BATTERY, Oem.XIAOMI).size)
    }

    // ------------------------------------------------------------------
    // 2. No @SystemApi actions anywhere.
    // ------------------------------------------------------------------

    @Test
    fun noSystemApiActionsInAnyChain() {
        // Matrix §0.1 — ACTION_ACCESSIBILITY_DETAILS_SETTINGS is @SystemApi
        // and threw when started on the API 35 emulator. It must never leak
        // into a chain, on any OEM, for any key, with any package override.
        for (key in allKeys) {
            for (oem in allOems) {
                for (pkg in listOf(SettingsIntents.APP_PACKAGE, "com.example.probe")) {
                    for (spec in SettingsIntents.intentSpecsFor(key, oem, pkg)) {
                        assertFalse(
                            "SystemApi action leaked — ${spec.describe()}",
                            spec.action.contains("ACCESSIBILITY_DETAILS_SETTINGS")
                        )
                        assertTrue(
                            "Action is not a settings deep link — ${spec.describe()}",
                            spec.action.startsWith("android.settings.")
                        )
                        assertTrue("Action is blank", spec.action.isNotBlank())
                    }
                }
            }
        }
    }

    // ------------------------------------------------------------------
    // 3. OEM detection (matrix §0.2 — case matters on real devices).
    // ------------------------------------------------------------------

    @Test
    fun detectOemHandlesCaseAndFamilies() {
        assertEquals(Oem.STOCK, SettingsIntents.detectOem("Google"))     // MANUFACTURER on the AVD
        assertEquals(Oem.STOCK, SettingsIntents.detectOem("google"))    // BRAND casing (matrix §0.2)
        assertEquals(Oem.STOCK, SettingsIntents.detectOem(null))
        assertEquals(Oem.STOCK, SettingsIntents.detectOem(""))
        assertEquals(Oem.STOCK, SettingsIntents.detectOem("motorola"))
        assertEquals(Oem.SAMSUNG, SettingsIntents.detectOem("samsung"))
        assertEquals(Oem.SAMSUNG, SettingsIntents.detectOem("SAMSUNG"))
        assertEquals(Oem.XIAOMI, SettingsIntents.detectOem("Xiaomi"))
        assertEquals(Oem.XIAOMI, SettingsIntents.detectOem("XIAOMI"))   // some builds
        assertEquals(Oem.OPPO, SettingsIntents.detectOem("OPPO"))
        assertEquals(Oem.OPPO, SettingsIntents.detectOem("OPLUS"))      // merged codebase
        assertEquals(Oem.OPPO, SettingsIntents.detectOem("OnePlus"))
        assertEquals(Oem.OPPO, SettingsIntents.detectOem("oplus"))
        assertEquals(Oem.OPPO, SettingsIntents.detectOem("realme"))
    }

    // ------------------------------------------------------------------
    // 4. Copy — real screen names, renamed label, hygiene sweep.
    // ------------------------------------------------------------------

    @Test
    fun stockNotificationWordingTracksTheAndroidVersion() {
        val android15 = SettingsIntents.stepCopy(PermissionKey.NOTIFICATIONS_ACCESS, Oem.STOCK, 35)
        assertTrue(
            "Android 15 renamed the screen (matrix §1.1)",
            android15.instruction.contains("Notification read, reply & control")
        )
        val android14 = SettingsIntents.stepCopy(PermissionKey.NOTIFICATIONS_ACCESS, Oem.STOCK, 34)
        assertTrue(
            "Android ≤14 wording (matrix §1.1)",
            android14.instruction.contains("Device & app notifications")
        )
        assertFalse(android14.instruction.contains("reply & control"))
    }

    @Test
    fun perOemInstructionsQuoteTheRealScreens() {
        // Matrix §7 — Samsung One UI.
        val samsungNotif = SettingsIntents.stepCopy(PermissionKey.NOTIFICATIONS_ACCESS, Oem.SAMSUNG, 35).instruction
        assertTrue(samsungNotif.contains("Advanced settings"))
        assertTrue(samsungNotif.contains("Device & app notifications"))
        assertTrue(samsungNotif.contains("Allow notification access"))
        assertTrue(
            SettingsIntents.stepCopy(PermissionKey.ACCESSIBILITY, Oem.SAMSUNG, 35).instruction
                .contains("Installed apps")
        )
        assertTrue(
            SettingsIntents.stepCopy(PermissionKey.BATTERY, Oem.SAMSUNG, 35).instruction
                .contains("Never sleeping apps")
        )
        assertTrue(
            SettingsIntents.stepCopy(PermissionKey.BATTERY, Oem.SAMSUNG, 35).instruction
                .contains("Battery and device care")
        )

        // Matrix §7 — Xiaomi MIUI / HyperOS.
        val xiaomiNotif = SettingsIntents.stepCopy(PermissionKey.NOTIFICATIONS_ACCESS, Oem.XIAOMI, 33).instruction
        assertTrue(xiaomiNotif.contains("Special app access"))
        assertTrue(xiaomiNotif.contains("Notification access"))
        assertTrue(
            SettingsIntents.stepCopy(PermissionKey.ACCESSIBILITY, Oem.XIAOMI, 33).instruction
                .contains("Additional settings")
        )
        assertTrue(
            SettingsIntents.stepCopy(PermissionKey.ACCESSIBILITY, Oem.XIAOMI, 33).instruction
                .contains("Downloaded services")
        )
        val xiaomiBattery = SettingsIntents.stepCopy(PermissionKey.BATTERY, Oem.XIAOMI, 33).instruction
        assertTrue(xiaomiBattery.contains("Autostart"))
        assertTrue(xiaomiBattery.contains("No restrictions"))

        // Matrix §7 — Oppo ColorOS / OnePlus OxygenOS.
        val oppoNotif = SettingsIntents.stepCopy(PermissionKey.NOTIFICATIONS_ACCESS, Oem.OPPO, 33).instruction
        assertTrue(oppoNotif.contains("Special app access"))
        val oppoBattery = SettingsIntents.stepCopy(PermissionKey.BATTERY, Oem.OPPO, 33).instruction
        assertTrue(oppoBattery.contains("Allow auto-launch"))
        assertTrue(oppoBattery.contains("Allow background activity"))

        // Matrix §7 / §3.1 — stock battery quotes the literal system dialog.
        val stockBattery = SettingsIntents.stepCopy(PermissionKey.BATTERY, Oem.STOCK, 35)
        assertTrue(stockBattery.instruction.contains("Let app always run in background?"))
        assertTrue(stockBattery.instruction.contains("App battery usage"))
        assertTrue(stockBattery.instruction.contains("Allow background usage"))
    }

    @Test
    fun accessibilityCopyUsesTheRenamedServiceLabel() {
        // The manifest label was renamed — the copy must match what the user
        // actually sees on the accessibility screen (matrix §2: the row title
        // IS the service label). Stock quotes the full label on the
        // "Downloaded apps" row and its "Use …" toggle; Samsung/Xiaomi/Oppo
        // list the row by app name (matrix §7 wording).
        assertEquals("LinkToMac Remote Control & Mirror", SettingsIntents.ACCESSIBILITY_SERVICE_LABEL)
        val stock = SettingsIntents.stepCopy(PermissionKey.ACCESSIBILITY, Oem.STOCK, 35).instruction
        assertTrue(
            "Stock quotes the renamed label on the row AND the Use toggle (matrix §2.2)",
            stock.split(SettingsIntents.ACCESSIBILITY_SERVICE_LABEL).size - 1 >= 2
        )
        assertTrue(stock.contains("Downloaded apps"))
        for (oem in listOf(Oem.SAMSUNG, Oem.XIAOMI, Oem.OPPO)) {
            val instruction = SettingsIntents.stepCopy(PermissionKey.ACCESSIBILITY, oem, 35).instruction
            assertTrue("$oem names the app row", instruction.contains("LinkToMac"))
            assertFalse("$oem no longer quotes the old label", instruction.contains("Wireless Touch"))
            assertFalse(instruction.contains("Mirror Bridge"))
        }
        // The StatusCatalog nudge also quotes the literal (renamed) label so
        // the Settings row stays recognizable.
        assertTrue(
            StatusCatalog.S.PERMISSION_ACCESSIBILITY.contains(SettingsIntents.ACCESSIBILITY_SERVICE_LABEL)
        )
    }

    @Test
    fun everyStepHasAPlainLanguageWhy() {
        for (key in allKeys) {
            for (oem in allOems) {
                val why = SettingsIntents.stepCopy(key, oem, 35).why
                assertTrue("$key/$oem why is non-empty", why.isNotBlank())
                assertFalse("$key/$oem why avoids jargon", why.contains("relay"))
            }
        }
    }

    @Test
    fun copyHygieneSweep() {
        // House voice rules + journey contract: never mention Google or
        // Firebase, never say "developer options" (the journey has no USB
        // step and the deep link only toasts when dev mode is off — matrix
        // §4.1), and follow the StatusCatalog rhythm rules (no ':' or '/').
        val sdks = listOf(29, 32, 33, 34, 35, 36)
        val banned = listOf(
            Regex("google", RegexOption.IGNORE_CASE),
            Regex("firebase", RegexOption.IGNORE_CASE),
            Regex("developer options", RegexOption.IGNORE_CASE),
            Regex("adb", RegexOption.IGNORE_CASE),
            Regex("relay", RegexOption.IGNORE_CASE),
            Regex(":"),     // nothing URL/port-shaped
            Regex("/"),     // no paths
        )
        for (key in allKeys) {
            for (oem in allOems) {
                for (sdk in sdks) {
                    val copy = SettingsIntents.stepCopy(key, oem, sdk)
                    val texts = listOfNotNull(copy.why, copy.instruction, copy.variantHint)
                    assertTrue("$key/$oem has instruction text", texts.any { it.isNotBlank() })
                    for (text in texts) {
                        for (pattern in banned) {
                            assertFalse(
                                "Banned pattern \"${pattern.pattern}\" in \"$text\"",
                                pattern.containsMatchIn(text)
                            )
                        }
                    }
                }
            }
        }
        // Restricted guidance follows the same rules.
        for (step in SettingsIntents.RESTRICTED_GUIDANCE_STEPS) {
            for (pattern in banned) {
                assertFalse("Banned pattern \"${pattern.pattern}\" in \"$step\"", pattern.containsMatchIn(step))
            }
        }
    }

    @Test
    fun variantHintsAreHonestPerOem() {
        // "Some phones put this under…" — the matrix's alternate paths.
        val samsungHint = SettingsIntents.stepCopy(PermissionKey.NOTIFICATIONS_ACCESS, Oem.SAMSUNG, 35).variantHint
        assertNotNull(samsungHint)
        assertTrue(samsungHint!!.contains("Special access"))
        val xiaomiHint = SettingsIntents.stepCopy(PermissionKey.NOTIFICATIONS_ACCESS, Oem.XIAOMI, 35).variantHint
        assertNotNull(xiaomiHint)
        assertTrue(xiaomiHint!!.contains("Device & app notifications"))
        val stockHint = SettingsIntents.stepCopy(PermissionKey.NOTIFICATIONS_ACCESS, Oem.STOCK, 35).variantHint
        assertNull("Stock Android is the canonical path — no variant hint", stockHint)
    }

    @Test
    fun optionalChipLabelsMarkTheOptionalTrio() {
        for (key in SettingsIntents.OPTIONAL_KEYS) {
            val label = SettingsIntents.optionalChipLabel(key)
            assertNotNull("$key needs an Optional chip", label)
            assertTrue(label!!.startsWith("Optional"))
        }
        for (key in listOf(
            PermissionKey.NOTIFICATIONS_ACCESS,
            PermissionKey.ACCESSIBILITY,
            PermissionKey.BATTERY,
        )) {
            assertNull("$key is required — no chip", SettingsIntents.optionalChipLabel(key))
        }
        assertTrue(
            "Camera & Microphone uses the webcam & calls phrase",
            SettingsIntents.optionalChipLabel(PermissionKey.CAMERA_MIC)!!
                .contains("for webcam & calls features")
        )
    }

    // ------------------------------------------------------------------
    // 5. Restricted settings (matrix §0.3).
    // ------------------------------------------------------------------

    @Test
    fun restrictedGuidanceTargetsTheTwoBlockedStepsFromAndroid13() {
        for (sdk in listOf(29, 32)) {
            for (key in allKeys) {
                assertFalse("$key at API $sdk — no restricted popup", SettingsIntents.needsRestrictedGuidance(key, sdk))
            }
        }
        for (sdk in listOf(33, 34, 35, 36)) {
            assertTrue(
                "Notification access at API $sdk is blocked for sideloaded apps",
                SettingsIntents.needsRestrictedGuidance(PermissionKey.NOTIFICATIONS_ACCESS, sdk)
            )
            assertTrue(
                "Accessibility at API $sdk is blocked for sideloaded apps",
                SettingsIntents.needsRestrictedGuidance(PermissionKey.ACCESSIBILITY, sdk)
            )
            for (key in listOf(PermissionKey.BATTERY, PermissionKey.CAMERA_MIC, PermissionKey.COMMS_SMS_PHONE, PermissionKey.FILES)) {
                assertFalse(
                    "$key at API $sdk is NOT restricted",
                    SettingsIntents.needsRestrictedGuidance(key, sdk)
                )
            }
        }
    }

    @Test
    fun restrictedGuidanceStepsMatchTheMatrixRemedy() {
        val steps = SettingsIntents.RESTRICTED_GUIDANCE_STEPS
        assertEquals("Three remedy steps (matrix §0.3)", 3, steps.size)
        val joined = steps.joinToString(" ")
        assertTrue(joined.contains("Apps → LinkToMac"))
        assertTrue(joined.contains("Allow restricted settings"))
        assertTrue(joined.contains("⋮"))
        assertTrue(steps[2].contains("Open the settings screen"))
    }

    // ------------------------------------------------------------------
    // 6. Journey logic — ordering by user value, skip-granted.
    // ------------------------------------------------------------------

    @Test
    fun stepOrderFollowsUserValue() {
        // Matrix contract — required steps first (notifications, remote
        // control, background), optional trio last.
        assertEquals(
            listOf(
                PermissionKey.NOTIFICATIONS_ACCESS,
                PermissionKey.ACCESSIBILITY,
                PermissionKey.BATTERY,
                PermissionKey.CAMERA_MIC,
                PermissionKey.COMMS_SMS_PHONE,
                PermissionKey.FILES,
            ),
            SettingsIntents.PERMISSION_ORDER
        )
        assertEquals(
            setOf(PermissionKey.CAMERA_MIC, PermissionKey.COMMS_SMS_PHONE, PermissionKey.FILES),
            SettingsIntents.OPTIONAL_KEYS
        )
    }

    @Test
    fun pendingStepsSkipGrantedOnesAndPreserveOrder() {
        val states = mapOf(
            PermissionKey.NOTIFICATIONS_ACCESS to true,
            PermissionKey.ACCESSIBILITY to false,
            PermissionKey.BATTERY to true,
        )
        assertEquals(
            listOf(
                PermissionKey.ACCESSIBILITY,
                PermissionKey.CAMERA_MIC,
                PermissionKey.COMMS_SMS_PHONE,
                PermissionKey.FILES,
            ),
            SettingsIntents.pendingSteps(states)
        )
    }

    @Test
    fun pendingStepsWithNothingGrantedReturnsTheFullOrder() {
        assertEquals(
            SettingsIntents.PERMISSION_ORDER,
            SettingsIntents.pendingSteps(emptyMap())
        )
    }

    @Test
    fun pendingStepsAllGrantedIsEmpty() {
        val states = SettingsIntents.PERMISSION_ORDER.associateWith { true }
        assertTrue(SettingsIntents.pendingSteps(states).isEmpty())
    }

    @Test
    fun remainingStepsDropsDoneAndSkipped() {
        val total = SettingsIntents.PERMISSION_ORDER
        val done = setOf(PermissionKey.NOTIFICATIONS_ACCESS)
        val skipped = setOf(PermissionKey.CAMERA_MIC)
        assertEquals(
            listOf(
                PermissionKey.ACCESSIBILITY,
                PermissionKey.BATTERY,
                PermissionKey.COMMS_SMS_PHONE,
                PermissionKey.FILES,
            ),
            SettingsIntents.remainingSteps(total, done, skipped)
        )
        // Celebration gate: everything done → nothing remaining.
        assertTrue(SettingsIntents.remainingSteps(total, total.toSet(), emptySet()).isEmpty())
        assertTrue(SettingsIntents.remainingSteps(total, done, total.toSet()).isEmpty())
    }

    @Test
    fun permissionStateListCarriesOptionalFlagsInOrder() {
        val states = mapOf(
            PermissionKey.NOTIFICATIONS_ACCESS to true,
            PermissionKey.FILES to true,
        )
        val list = SettingsIntents.permissionStateList(states)
        assertEquals(SettingsIntents.PERMISSION_ORDER, list.map { it.key })
        assertTrue(list.first { it.key == PermissionKey.NOTIFICATIONS_ACCESS }.granted)
        assertTrue(list.first { it.key == PermissionKey.FILES }.granted)
        assertFalse(list.first { it.key == PermissionKey.ACCESSIBILITY }.granted)
        for (state in list) {
            assertEquals(
                "${state.key} optional flag",
                state.key in SettingsIntents.OPTIONAL_KEYS,
                state.optional
            )
        }
    }

    @Test
    fun intentSpecDescriptionsArePure() {
        val spec = SettingsIntents.IntentSpec("android.settings.X", "package:com.example")
        assertEquals("android.settings.X package:com.example", spec.describe())
        val bare = SettingsIntents.IntentSpec("android.settings.Y")
        assertEquals("android.settings.Y", bare.describe())
    }
}
