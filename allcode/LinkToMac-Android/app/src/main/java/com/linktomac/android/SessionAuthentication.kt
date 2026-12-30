package com.linktomac.android

/** Pure mutual-authentication decisions for the control-channel handshake. */
object SessionAuthentication {
    enum class HelloDecision { ACCEPT, REJECT, WAIT }

    fun hello(expectedToken: String, presentedToken: String, isUsb: Boolean): HelloDecision = when {
        presentedToken.isEmpty() -> HelloDecision.WAIT
        expectedToken.isNotEmpty() && presentedToken == expectedToken -> HelloDecision.ACCEPT
        expectedToken.isNotEmpty() && presentedToken != expectedToken -> HelloDecision.REJECT
        // Physical USB is the only path that may bootstrap without a QR token.
        isUsb -> HelloDecision.ACCEPT
        else -> HelloDecision.WAIT
    }

    fun canAcceptPairApproval(sessionToken: String, approvedToken: String, isUsb: Boolean = false): Boolean =
        approvedToken.isNotEmpty() && (sessionToken.isEmpty() || isUsb)
}
