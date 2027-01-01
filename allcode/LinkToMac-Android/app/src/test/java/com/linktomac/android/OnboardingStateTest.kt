package com.linktomac.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OnboardingStateTest {

    @Test
    fun mandatoryLoginBlocksDashboardWhenSignedOut() {
        val completed = OnboardingSnapshot(
            version = OnboardingStep.CURRENT_VERSION,
            completed = true,
            step = OnboardingStep.COMPLETED,
            loginStatus = LoginStatus.SIGNED_IN,
        )
        assertTrue(OnboardingStateMachine.mustShowOnboarding(completed, isCurrentlySignedIn = false))
        assertFalse(OnboardingStateMachine.mustShowOnboarding(completed, isCurrentlySignedIn = true))
    }

    @Test
    fun incompleteOrOldVersionForcesOnboardingEvenWhenSignedIn() {
        val incomplete = OnboardingSnapshot(version = 1, completed = false)
        assertTrue(OnboardingStateMachine.mustShowOnboarding(incomplete, isCurrentlySignedIn = true))

        val oldVersion = OnboardingSnapshot(version = 0, completed = true)
        assertTrue(OnboardingStateMachine.mustShowOnboarding(oldVersion, isCurrentlySignedIn = true))
    }

    @Test
    fun accountStepDoesNotAdvanceUntilSignedIn() {
        assertEquals(
            OnboardingStep.ACCOUNT,
            OnboardingStateMachine.nextStep(OnboardingStep.ACCOUNT, isCurrentlySignedIn = false),
        )
        assertEquals(
            OnboardingStep.DEVICE_NAME,
            OnboardingStateMachine.nextStep(OnboardingStep.ACCOUNT, isCurrentlySignedIn = true),
        )
    }

    @Test
    fun sanitizeDeviceNameStripsWhitespaceAndCapsLength() {
        assertEquals("Work Pixel", OnboardingStateMachine.sanitizeDeviceName("  Work   \n Pixel  ", "Fallback"))
        assertEquals("Fallback", OnboardingStateMachine.sanitizeDeviceName("   ", "Fallback"))
        val long = "A".repeat(60)
        assertEquals(40, OnboardingStateMachine.sanitizeDeviceName(long, "Fallback").length)
    }

    @Test
    fun companionFlavorDropsPlayProtectTriggerPermissions() {
        val companion = OnboardingStateMachine.permissionOrderForFlavor(isFullFlavor = false)
        assertFalse(companion.contains(PermissionKey.NOTIFICATIONS_ACCESS))
        assertFalse(companion.contains(PermissionKey.ACCESSIBILITY))
        assertFalse(companion.contains(PermissionKey.COMMS_SMS_PHONE))
        assertTrue(companion.contains(PermissionKey.BATTERY))
        assertTrue(companion.contains(PermissionKey.CAMERA_MIC))
        assertTrue(companion.contains(PermissionKey.FILES))

        val full = OnboardingStateMachine.permissionOrderForFlavor(isFullFlavor = true)
        assertEquals(SettingsIntents.PERMISSION_ORDER, full)
    }

    @Test
    fun flushAccountStateDetectsUidChange() {
        assertTrue(OnboardingStateMachine.shouldFlushAccountState("uid-a", "uid-b"))
        assertTrue(OnboardingStateMachine.shouldFlushAccountState("uid-a", null))
        assertFalse(OnboardingStateMachine.shouldFlushAccountState("uid-a", "uid-a"))
        assertFalse(OnboardingStateMachine.shouldFlushAccountState(null, "uid-b"))
    }
}
