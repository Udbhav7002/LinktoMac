package com.linktomac.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Unit tests for the extracted reconnect strategy (ReconnectPlanner) and the
 * shared endpoint sanitizer (EndpointParser). These exercise the REAL shipping
 * logic — the same objects LinkConnectionService consults on every reconnect
 * tick — not a replica, so any behavior change must update these tests.
 */
class ReconnectPlannerTest {

    // =========================================================================
    // 1. Backoff computation (exponential growth with cap)
    // =========================================================================

    @Test
    fun testBackoffGrowsExponentiallyAndCaps() {
        var delay = ReconnectPlanner.INITIAL_BACKOFF_MS
        val observed = mutableListOf<Long>()
        repeat(8) {
            observed.add(delay)
            delay = ReconnectPlanner.nextBackoffMs(delay)
        }
        // 1.5x growth: 1500, 2250, 3375, 5062, 7593 then capped at 10s forever.
        assertEquals(listOf(1500L, 2250L, 3375L, 5062L, 7593L, 10000L, 10000L, 10000L), observed)
    }

    @Test
    fun testBackoffCapIsNeverExceeded() {
        var delay = ReconnectPlanner.MAX_BACKOFF_MS
        repeat(20) { delay = ReconnectPlanner.nextBackoffMs(delay) }
        assertTrue(delay <= ReconnectPlanner.MAX_BACKOFF_MS)
    }

    // =========================================================================
    // 2. Target selection: relay mode, mDNS-first, saved-host fallbacks
    // =========================================================================

    @Test
    fun testRemoteModePinsSavedRelayHostEvenWhenMdnsKnowsBetter() {
        val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
            savedMode = "remote",
            savedHost = "a.pinggy.io",
            savedWifiHost = "192.168.1.50",
            savedPort = 44321,
            mdnsResolved = Pair("192.168.1.99", 54921),
            usbBridgeLive = false
        ))
        assertEquals("a.pinggy.io", target?.host)
        assertEquals(44321, target?.port)
        assertEquals("Remote Relay", target?.transport)
    }

    @Test
    fun testRemoteModeWithBlankHostFallsBackToMdns() {
        val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
            savedMode = "remote",
            savedHost = "",
            savedWifiHost = null,
            savedPort = 54921,
            mdnsResolved = Pair("192.168.1.50", 54921),
            usbBridgeLive = false
        ))
        assertEquals("192.168.1.50", target?.host)
        assertEquals("Local Wi-Fi", target?.transport)
    }

    @Test
    fun testLocalModePrefersFreshMdnsResolution() {
        // Mac picked up a new DHCP lease; the freshly discovered mDNS endpoint
        // must win over the stale saved host.
        val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
            savedMode = "local",
            savedHost = "192.168.1.50",
            savedWifiHost = "192.168.1.50",
            savedPort = 54921,
            mdnsResolved = Pair("192.168.1.55", 54921),
            usbBridgeLive = false
        ))
        assertEquals("192.168.1.55", target?.host)
        assertEquals(54921, target?.port)
    }

    @Test
    fun testLocalModeFallsBackToSavedHostWhenMdnsSilent() {
        val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
            savedMode = "local",
            savedHost = "192.168.1.50",
            savedWifiHost = "192.168.1.50",
            savedPort = 54921,
            mdnsResolved = null,
            usbBridgeLive = false
        ))
        assertEquals("192.168.1.50", target?.host)
        assertEquals("Local Wi-Fi", target?.transport)
    }

    // =========================================================================
    // 3. The USB loopback trap
    // =========================================================================

    @Test
    fun testLoopbackWithNoBridgeFallsBackToRememberedLanHost() {
        // A USB session overwrote lastHost with 127.0.0.1 and then the cable
        // was unplugged: the reconnect must dial the remembered LAN address,
        // never hammer loopback forever.
        val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
            savedMode = "local",
            savedHost = "127.0.0.1",
            savedWifiHost = "192.168.1.77",
            savedPort = 54921,
            mdnsResolved = null,
            usbBridgeLive = false
        ))
        assertEquals("192.168.1.77", target?.host)
        assertEquals(ReconnectPlanner.DEFAULT_PORT, target?.port)
        assertEquals("Local Wi-Fi", target?.transport)
    }

    @Test
    fun testLoopbackWithNoBridgeAndNoLanMemorySkipsDialing() {
        // Nothing to fall back on: return null so the service re-plans and the
        // USB monitor re-detects the cable, instead of dialing loopback in a
        // tight loop.
        val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
            savedMode = "local",
            savedHost = "127.0.0.1",
            savedWifiHost = null,
            savedPort = 54921,
            mdnsResolved = null,
            usbBridgeLive = false
        ))
        assertNull(target)
    }

    @Test
    fun testLoopbackWithLiveBridgeDialsUsb() {
        val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
            savedMode = "local",
            savedHost = "127.0.0.1",
            savedWifiHost = "192.168.1.77",
            savedPort = 54921,
            mdnsResolved = null,
            usbBridgeLive = true
        ))
        assertEquals("127.0.0.1", target?.host)
        assertEquals("USB", target?.transport)
    }

    @Test
    fun testNothingSavedYieldsNoTarget() {
        val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
            savedMode = "",
            savedHost = null,
            savedWifiHost = null,
            savedPort = 54921,
            mdnsResolved = null,
            usbBridgeLive = false
        ))
        assertNull(target)
    }

    // =========================================================================
    // 4. Transport attribution truth (status pills)
    // =========================================================================

    @Test
    fun testTransportAttributionMatrix() {
        // Loopback is always USB, even with remote mode forced.
        assertEquals("USB", ReconnectPlanner.transportFor("127.0.0.1", false))
        assertEquals("USB", ReconnectPlanner.transportFor("127.0.0.1", true))
        assertEquals("USB", ReconnectPlanner.transportFor("localhost", false))

        // Relay endpoints.
        assertEquals("Remote Relay", ReconnectPlanner.transportFor("a.pinggy.io", true))
        assertEquals("Remote Relay", ReconnectPlanner.transportFor("ekxys.run.pinggy-free.link", false))

        // RFC1918 LAN ranges.
        assertEquals("Local Wi-Fi", ReconnectPlanner.transportFor("192.168.1.15", false))
        assertEquals("Local Wi-Fi", ReconnectPlanner.transportFor("10.0.4.1", false))
        assertEquals("Local Wi-Fi", ReconnectPlanner.transportFor("172.16.0.10", false))
        assertEquals("Local Wi-Fi", ReconnectPlanner.transportFor("172.31.255.255", false))
        assertEquals("Local Wi-Fi", ReconnectPlanner.transportFor("mac.local", false))

        // Public 172.x (Cloudflare range 172.67.x.x) is NOT Wi-Fi — fixed
        // classification; the naive startsWith("172.") misattributed it.
        assertEquals("Remote Relay", ReconnectPlanner.transportFor("172.67.1.1", false))
        assertEquals("Remote Relay", ReconnectPlanner.transportFor("172.32.0.1", false))
    }

    // =========================================================================
    // 5. EndpointParser adversarial cases
    // =========================================================================

    @Test
    fun testSchemePrefixesStrippedCaseInsensitively() {
        assertEquals("a.pinggy.io", EndpointParser.sanitize("tcp://a.pinggy.io:44321").host)
        assertEquals(44321, EndpointParser.sanitize("tcp://a.pinggy.io:44321").port)
        assertEquals("a.pinggy.io", EndpointParser.sanitize("TCP://a.pinggy.io:44321").host)
        assertEquals(44321, EndpointParser.sanitize("TCP://a.pinggy.io:44321").port)
        assertEquals("a.pinggy.io", EndpointParser.sanitize("https://a.pinggy.io:44321").host)
        assertEquals("192.168.1.15", EndpointParser.sanitize("http://192.168.1.15:54921").host)
    }

    @Test
    fun testTrailingSlashDoesNotBreakEmbeddedPort() {
        val parsed = EndpointParser.sanitize("tcp://a.pinggy.io:44321/")
        assertEquals("a.pinggy.io", parsed.host)
        assertEquals(44321, parsed.port)
    }

    @Test
    fun testInvalidPortsFallBackToDefault() {
        assertEquals(54921, EndpointParser.sanitize("a.pinggy.io:70000").port)
        assertEquals(54921, EndpointParser.sanitize("a.pinggy.io:-1").port)
        assertEquals(54921, EndpointParser.sanitize("a.pinggy.io:notaport").port)
        assertEquals(54921, EndpointParser.sanitize("a.pinggy.io:").port)
        assertEquals(65535, EndpointParser.sanitize("a.pinggy.io:65535").port)
        assertEquals(1, EndpointParser.sanitize("a.pinggy.io:1").port)
    }

    @Test
    fun testNonNumericPortKeepsHostWhole() {
        assertEquals("a.pinggy.io", EndpointParser.sanitize("a.pinggy.io:notaport").host)
    }

    @Test
    fun testIpv6IsNotTruncated() {
        // Bare IPv6 (multiple colons) must survive intact with default port.
        val bare = EndpointParser.sanitize("fe80::1")
        assertEquals("fe80::1", bare.host)
        assertEquals(54921, bare.port)
        // Bracketed IPv6 with port.
        val bracketed = EndpointParser.sanitize("[::1]:54921")
        assertEquals("::1", bracketed.host)
        assertEquals(54921, bracketed.port)
    }

    @Test
    fun testClassifyMode() {
        assertEquals("", EndpointParser.classifyMode("192.168.1.42"))
        assertEquals("", EndpointParser.classifyMode("127.0.0.1"))
        assertEquals("", EndpointParser.classifyMode("macbook-pro.local"))
        assertEquals("", EndpointParser.classifyMode("10.3.9.246"))
        assertEquals("remote", EndpointParser.classifyMode("free.pinggy.link"))
        assertEquals("remote", EndpointParser.classifyMode("172.67.1.1"))
    }
}
