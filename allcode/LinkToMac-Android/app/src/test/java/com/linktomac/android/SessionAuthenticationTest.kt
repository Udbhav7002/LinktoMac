package com.linktomac.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SessionAuthenticationTest {
    @Test
    fun returningMacMustProveTheSameToken() {
        assertEquals(
            SessionAuthentication.HelloDecision.ACCEPT,
            SessionAuthentication.hello("123456", "123456", isUsb = false)
        )
        assertEquals(
            SessionAuthentication.HelloDecision.REJECT,
            SessionAuthentication.hello("123456", "654321", isUsb = false)
        )
        assertEquals(
            SessionAuthentication.HelloDecision.WAIT,
            SessionAuthentication.hello("123456", "", isUsb = false)
        )
    }

    @Test
    fun onlyUsbMayBootstrapWithoutAStoredToken() {
        assertEquals(
            SessionAuthentication.HelloDecision.ACCEPT,
            SessionAuthentication.hello("", "123456", isUsb = true)
        )
        assertEquals(
            SessionAuthentication.HelloDecision.WAIT,
            SessionAuthentication.hello("", "123456", isUsb = false)
        )
    }

    @Test
    fun pairApprovalOnlyAppliesToFirstTimeKnock() {
        assertTrue(SessionAuthentication.canAcceptPairApproval("", "123456"))
        assertFalse(SessionAuthentication.canAcceptPairApproval("existing", "123456"))
        assertFalse(SessionAuthentication.canAcceptPairApproval("", ""))
    }
}
