package com.linktomac.android

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Empirical Adversarial Challenger Test Suite
 *
 * Stress-tests QR code payload handling, host sanitization, connection parameter parsing,
 * transport state resolution, and reconnection priority under network disruptions.
 *
 * IMPORTANT: these tests exercise the REAL shipping logic
 * ([EndpointParser], [ReconnectPlanner], [WireProtocol]) — not inline
 * replicas. A past audit caught a harness that embedded a copy of buggy
 * logic and could therefore never fail; these tests are wired to fail when
 * the production behavior changes.
 */
class AdversarialConnectionStressTest {

    data class ParsedConnection(
        val host: String,
        val port: Int,
        val token: String,
        val macName: String,
        val mode: String
    )

    /**
     * Manual input parsing via the real EndpointParser (MainActivity path).
     */
    private fun parseManualInput(input: String, token: String = ""): ParsedConnection {
        val sanitized = EndpointParser.sanitize(input)
        return ParsedConnection(sanitized.host, sanitized.port, token, "", EndpointParser.classifyMode(sanitized.host))
    }

    /**
     * Transport resolution via the real ReconnectPlanner (LinkConnectionService path).
     */
    private fun resolveTransport(host: String, mode: String): String =
        ReconnectPlanner.transportFor(host, mode == "remote")

    /**
     * Reconnect target resolution via the real ReconnectPlanner
     * (LinkConnectionService.scheduleReconnect path).
     */
    private fun resolveReconnectTarget(
        savedMode: String,
        savedHost: String?,
        savedPort: Int,
        discoveredMacHost: String,
        discoveredMacPort: Int
    ): Pair<String?, Int?> {
        val target = ReconnectPlanner.selectTarget(ReconnectPlanner.ReconnectContext(
            savedMode = savedMode,
            savedHost = savedHost,
            savedWifiHost = null,
            savedPort = savedPort,
            mdnsResolved = if (discoveredMacHost.isNotEmpty()) Pair(discoveredMacHost, discoveredMacPort) else null,
            usbBridgeLive = false
        ))
        return Pair(target?.host, target?.port)
    }

    // =========================================================================
    // 1. HOST SANITIZATION & ADVERSARIAL SCHEME PREFIXES
    // =========================================================================

    @Test
    fun testValidSchemePrefixStripping() {
        // tcp://
        val (h1, p1) = EndpointParser.sanitize("tcp://ekxys.run.pinggy-free.link:45935", 54921)
        assertEquals("ekxys.run.pinggy-free.link", h1)
        assertEquals(45935, p1)

        // http://
        val (h2, p2) = EndpointParser.sanitize("http://192.168.1.15:54921", 54921)
        assertEquals("192.168.1.15", h2)
        assertEquals(54921, p2)

        // https://
        val (h3, p3) = EndpointParser.sanitize("https://a.pinggy.io:44321", 54921)
        assertEquals("a.pinggy.io", h3)
        assertEquals(44321, p3)
    }

    @Test
    fun testAdversarialSchemePrefixes() {
        // FIXED: uppercase scheme prefixes are now stripped (was case-sensitive).
        val (hUpper, pUpper) = EndpointParser.sanitize("TCP://a.pinggy.io:44321", 54921)
        assertEquals("Uppercase scheme prefix must be stripped", "a.pinggy.io", hUpper)
        assertEquals("Uppercase scheme prefix must preserve embedded port", 44321, pUpper)

        // FIXED: trailing slash no longer breaks embedded port parsing.
        val (hSlash, pSlash) = EndpointParser.sanitize("tcp://a.pinggy.io:44321/", 54921)
        assertEquals("a.pinggy.io", hSlash)
        assertEquals(44321, pSlash)
    }

    @Test
    fun testAdversarialEmbeddedPortHandling() {
        // Embedded port overrides fallback
        val (h1, p1) = EndpointParser.sanitize("a.pinggy.io:44321", 54921)
        assertEquals("a.pinggy.io", h1)
        assertEquals(44321, p1)

        // Non-numeric port in host "a.pinggy.io:notaport"
        val (h2, p2) = EndpointParser.sanitize("a.pinggy.io:notaport", 54921)
        assertEquals("Non-numeric port falls back safely to default port", 54921, p2)
        assertEquals("a.pinggy.io", h2)

        // Empty port after colon "a.pinggy.io:"
        val (_, p3) = EndpointParser.sanitize("a.pinggy.io:", 54921)
        assertEquals("Empty port after colon falls back to default port", 54921, p3)

        // FIXED: IPv6 addresses are no longer truncated at the first colon.
        val (hIpv6, _) = EndpointParser.sanitize("fe80::1", 54921)
        assertEquals("IPv6 must not be truncated", "fe80::1", hIpv6)
    }

    @Test
    fun testPortRangeBoundaries() {
        // Valid edge: 65535
        val (_, pMax) = EndpointParser.sanitize("a.pinggy.io:65535", 54921)
        assertEquals(65535, pMax)

        // Valid edge: 1
        val (_, pMin) = EndpointParser.sanitize("a.pinggy.io:1", 54921)
        assertEquals(1, pMin)

        // FIXED: port > 65535 is invalid and falls back to the default rather
        // than dialing an impossible port.
        val (_, pOver) = EndpointParser.sanitize("a.pinggy.io:70000", 54921)
        assertEquals(54921, pOver)

        // FIXED: negative port falls back to the default rather than dialing it.
        val (_, pNeg) = EndpointParser.sanitize("a.pinggy.io:-1", 54921)
        assertEquals(54921, pNeg)
    }

    // =========================================================================
    // 2. MANUAL CONNECTION INPUT ADVERSARIAL TESTS
    // =========================================================================

    @Test
    fun testManualInputSanitizationVariations() {
        // Plain IP
        val p1 = parseManualInput("192.168.1.42")
        assertEquals("192.168.1.42", p1.host)
        assertEquals(54921, p1.port)
        assertEquals("", p1.mode) // Local IP -> mode empty

        // IP with custom port
        val p2 = parseManualInput("192.168.1.42:60000")
        assertEquals("192.168.1.42", p2.host)
        assertEquals(60000, p2.port)
        assertEquals("", p2.mode)

        // TCP Scheme with remote relay domain and port
        val p3 = parseManualInput("tcp://free.pinggy.link:45935")
        assertEquals("free.pinggy.link", p3.host)
        assertEquals(45935, p3.port)
        assertEquals("remote", p3.mode) // Remote domain -> mode remote

        // USB Loopback
        val p4 = parseManualInput("127.0.0.1:54921")
        assertEquals("127.0.0.1", p4.host)
        assertEquals(54921, p4.port)
        assertEquals("", p4.mode) // Loopback -> mode empty

        // Hostname ending in .local
        val p5 = parseManualInput("macbook-pro.local:54921")
        assertEquals("macbook-pro.local", p5.host)
        assertEquals(54921, p5.port)
        assertEquals("", p5.mode) // .local -> local Wi-Fi mode

        // FIXED: https:// prefix is stripped in manual input (was truncated
        // the host to "https").
        val pHttps = parseManualInput("https://a.pinggy.io:44321")
        assertEquals("a.pinggy.io", pHttps.host)
        assertEquals("remote", pHttps.mode)
    }

    // =========================================================================
    // 3. TRANSPORT STATE RESOLUTION TESTS
    // =========================================================================

    @Test
    fun testTransportStateResolutionMatrix() {
        // USB Loopback always resolves to USB
        assertEquals("USB", resolveTransport("127.0.0.1", ""))
        assertEquals("USB", resolveTransport("127.0.0.1", "local"))
        assertEquals("USB", resolveTransport("127.0.0.1", "remote"))

        // Remote Relay domains with explicit remote mode
        assertEquals("Remote Relay", resolveTransport("a.pinggy.io", "remote"))
        assertEquals("Remote Relay", resolveTransport("free.pinggy.link", "remote"))
        assertEquals("Remote Relay", resolveTransport("relay.linktomac.com", "remote"))

        // Remote Relay domain without explicit mode (auto-detected as remote because not local)
        assertEquals("Remote Relay", resolveTransport("a.pinggy.io", ""))
        assertEquals("Remote Relay", resolveTransport("ekxys.run.pinggy-free.link", ""))

        // Local Wi-Fi subnets without remote mode
        assertEquals("Local Wi-Fi", resolveTransport("192.168.1.15", ""))
        assertEquals("Local Wi-Fi", resolveTransport("10.0.4.1", ""))
        assertEquals("Local Wi-Fi", resolveTransport("172.16.0.10", ""))
        assertEquals("Local Wi-Fi", resolveTransport("mac.local", ""))

        // Explicit remote mode overrides local-looking IP (e.g. tunnel listening on local-like address)
        assertEquals("Remote Relay", resolveTransport("192.168.1.15", "remote"))
        assertEquals("Remote Relay", resolveTransport("10.0.0.1", "remote"))

        // FIXED: public IP in 172.x (Cloudflare 172.67.x.x) is no longer
        // misattributed to "Local Wi-Fi" by a naive startsWith("172.").
        assertEquals("Remote Relay", resolveTransport("172.67.1.1", ""))
    }

    // =========================================================================
    // 4. RECONNECTION LOGIC & NETWORK DROP PRIORITY TESTS
    // =========================================================================

    @Test
    fun testRemoteRelayReconnectIgnoresStaleMdns() {
        // SCENARIO: User was connected over Remote Relay (WAN) to a.pinggy.io:44321.
        // A network drop occurs (e.g. cellular handoff or Wi-Fi disconnected).
        // A stale mDNS discovery record exists from a previous local Wi-Fi session (192.168.1.99:54921).
        // Verification: Reconnection MUST prioritize savedHost (a.pinggy.io:44321) over stale mDNS!
        val (targetHost, targetPort) = resolveReconnectTarget(
            savedMode = "remote",
            savedHost = "a.pinggy.io",
            savedPort = 44321,
            discoveredMacHost = "192.168.1.99",
            discoveredMacPort = 54921
        )

        assertEquals("Reconnection under remote mode must stick to remote host", "a.pinggy.io", targetHost)
        assertEquals("Reconnection under remote mode must stick to remote port", 44321, targetPort)
    }

    @Test
    fun testLocalWifiReconnectPrioritizesMdnsDiscovery() {
        // SCENARIO: User was connected over Local Wi-Fi to 192.168.1.50.
        // Mac acquires a new DHCP lease on 192.168.1.55 and mDNS broadcasts the new IP.
        // Verification: In local mode, freshly discovered mDNS host (192.168.1.55) must take priority!
        val (targetHost, targetPort) = resolveReconnectTarget(
            savedMode = "local",
            savedHost = "192.168.1.50",
            savedPort = 54921,
            discoveredMacHost = "192.168.1.55",
            discoveredMacPort = 54921
        )

        assertEquals("Reconnection under local mode should adopt discovered mDNS host", "192.168.1.55", targetHost)
        assertEquals(54921, targetPort)
    }

    @Test
    fun testLocalWifiFallbackToSavedHostWhenMdnsSilent() {
        // SCENARIO: User was connected over Local Wi-Fi, network drops, and mDNS hasn't resolved yet.
        // Verification: Must fall back to savedHost rather than stalling.
        val (targetHost, targetPort) = resolveReconnectTarget(
            savedMode = "local",
            savedHost = "192.168.1.50",
            savedPort = 54921,
            discoveredMacHost = "",
            discoveredMacPort = 0
        )

        assertEquals("Reconnection must fallback to savedHost when mDNS is empty", "192.168.1.50", targetHost)
        assertEquals(54921, targetPort)
    }

    @Test
    fun testRemoteRelayFallbackWhenSavedHostBlank() {
        // SCENARIO: savedMode is "remote", but savedHost was somehow blank or null.
        // Verification: If mDNS host is present, should not crash and fall back to mDNS.
        val (targetHost, _) = resolveReconnectTarget(
            savedMode = "remote",
            savedHost = "",
            savedPort = 54921,
            discoveredMacHost = "192.168.1.50",
            discoveredMacPort = 54921
        )

        assertEquals("Should fallback to mDNS if remote savedHost is blank", "192.168.1.50", targetHost)
    }

    // =========================================================================
    // 5. WIRE PROTOCOL PACK FRAME STRESS TESTS
    // =========================================================================

    @Test
    fun testWireProtocolFrameHeaderIntegrity() {
        val testPayload = "Adversarial Wire Payload Test".toByteArray(Charsets.UTF_8)
        val packed = WireProtocol.packFrame(WireProtocol.FRAME_JSON, testPayload)

        assertEquals(5 + testPayload.size, packed.size)

        val bb = ByteBuffer.wrap(packed).order(ByteOrder.BIG_ENDIAN)
        val length = bb.int
        val opcode = bb.get()

        assertEquals(testPayload.size, length)
        assertEquals(WireProtocol.FRAME_JSON, opcode)

        val body = ByteArray(length)
        bb.get(body)
        assertArrayEquals(testPayload, body)
    }

    @Test
    fun testWireProtocolEmptyPayloadFrame() {
        val emptyPayload = ByteArray(0)
        val packed = WireProtocol.packFrame(WireProtocol.FRAME_JSON, emptyPayload)

        assertEquals(5, packed.size)
        val bb = ByteBuffer.wrap(packed).order(ByteOrder.BIG_ENDIAN)
        assertEquals(0, bb.int)
        assertEquals(WireProtocol.FRAME_JSON, bb.get())
    }

    @Test
    fun testWireProtocolLargePayloadFrame() {
        // 1 Megabyte payload
        val largePayload = ByteArray(1024 * 1024) { (it % 128).toByte() }
        val packed = WireProtocol.packFrame(WireProtocol.FRAME_VIDEO_JPEG, largePayload)

        assertEquals(5 + largePayload.size, packed.size)
        val bb = ByteBuffer.wrap(packed).order(ByteOrder.BIG_ENDIAN)
        assertEquals(largePayload.size, bb.int)
        assertEquals(WireProtocol.FRAME_VIDEO_JPEG, bb.get())
    }

    @Test
    fun testHostValidationRejectsMalformedManualInput() {
        assertFalse(EndpointParser.isValidHost("bad host"))
        assertFalse(EndpointParser.isValidHost("999.999.999.999"))
        assertFalse(EndpointParser.isValidHost("example.com/path"))
        assertFalse(EndpointParser.isValidHost(""))
        assertTrue(EndpointParser.isValidHost("192.168.1.20"))
        assertTrue(EndpointParser.isValidHost("macbook-pro.local"))
        assertTrue(EndpointParser.isValidHost("fe80::1"))
        assertTrue(EndpointParser.isValidHost("fe80::1%wlan0"))
        assertTrue(EndpointParser.isValidHost("session.run.pinggy-free.link"))
    }
}
