package com.linktomac.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CloudSessionSyncTest {

    @Test
    fun parseSessionFieldsHandlesDefaultsAndValues() {
        val parsed = CloudSessionSync.parseSessionFields(
            active = true,
            videoHost = "a.pinggy.io",
            videoPort = 44321L,
            controlHost = "a.pinggy.io",
            controlPort = 54921L,
            token = "0123456789abcdef0123456789abcdef0123",
            sessionId = "sess_test_123",
        )
        assertTrue(parsed.active)
        assertEquals("a.pinggy.io", parsed.videoHost)
        assertEquals(44321, parsed.videoPort)
        assertEquals("a.pinggy.io", parsed.controlHost)
        assertEquals(54921, parsed.controlPort)
        assertEquals("sess_test_123", parsed.sessionId)

        val fallback = CloudSessionSync.parseSessionFields(null, null, null, null, null, null, null)
        assertEquals(false, fallback.active)
        assertEquals(27189, fallback.videoPort)
        assertEquals(54921, fallback.controlPort)
        assertEquals("", fallback.videoHost)
    }

    @Test
    fun userProfilePayloadNormalizesEmailAndTracksOnboarding() {
        val payload = CloudSessionSync.buildUserProfilePayload(
            uid = "uid123",
            email = "  USER@Example.com ",
            displayName = " Alex ",
            photoUrl = "   ",
            languageCode = "en",
            onboardingCompleted = false,
            onboardingStep = "account",
            onboardingVersion = 1,
            appVersion = "1.64",
            isNewLogin = true,
        )
        assertEquals("uid123", payload["uid"])
        assertEquals("user@example.com", payload["email"])
        assertEquals("Alex", payload["displayName"])
        assertNull(payload["photoUrl"])
        assertEquals(false, payload["onboardingCompleted"])
        assertEquals("account", payload["onboardingStep"])
        assertEquals("android", payload["lastPlatform"])
        assertNotNull(payload["lastLoginAt"])
        assertNull(payload["onboardingCompletedAt"])
    }

    @Test
    fun validateFeedbackEnforcesBounds() {
        assertNull(CloudSessionSync.validateFeedback(5, "Great app!"))
        assertNotNull(CloudSessionSync.validateFeedback(0, "bad rating"))
        assertNotNull(CloudSessionSync.validateFeedback(6, "bad rating"))
        assertNotNull(CloudSessionSync.validateFeedback(4, "x".repeat(2001)))
    }

    @Test
    fun devicePayloadIncludesFlavorAndPlatform() {
        val payload = CloudSessionSync.buildDevicePayload(
            deviceId = "dev-1",
            displayName = "Work Pixel",
            model = "Google Pixel 10a",
            osVersion = "Android 17 (API 37)",
            appVersion = "1.64",
            flavor = "companion",
            onboardingCompleted = true,
            onboardingStep = "completed",
            corePermissionsReady = true,
        )
        assertEquals("android", payload["platform"])
        assertEquals("companion", payload["flavor"])
        assertEquals("Work Pixel", payload["displayName"])
        assertEquals(true, payload["onboardingCompleted"])
    }
}
