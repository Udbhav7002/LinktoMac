package com.linktomac.android

/**
 * Pure, side-effect-free connection strategy extracted from
 * [LinkConnectionService] so reconnect target selection, the USB loopback
 * trap, backoff growth, and endpoint parsing are unit-testable without any
 * Android framework dependency.
 *
 * The service feeds in observed facts (prefs, mDNS resolution, USB probe
 * result); this object decides WHAT to dial and HOW LONG to wait. It never
 * touches sockets, prefs, or the UI.
 */
object ReconnectPlanner {

    const val INITIAL_BACKOFF_MS = 1500L
    const val MAX_BACKOFF_MS = 10_000L

    /** Wait between re-plans when no dialable target exists this tick. */
    const val REPLAN_DELAY_MS = 3000L

    data class ReconnectContext(
        /** Prefs "lastMode": "remote" for Remote Relay, "" / "local" otherwise. */
        val savedMode: String,
        /** Prefs "lastHost" — may be USB loopback (127.0.0.1) after a USB session. */
        val savedHost: String?,
        /** Prefs "lastWifiHost" — never loopback; the LAN address when last seen. */
        val savedWifiHost: String?,
        /** Prefs "lastPort". */
        val savedPort: Int,
        /** mDNS-first resolution of the PAIRED Mac (resolvePairedMacEndpoint), or null. */
        val mdnsResolved: Pair<String, Int>?,
        /** True when a live loopback:54921 probe just succeeded (USB cable bridge). */
        val usbBridgeLive: Boolean
    )

    data class ReconnectTarget(
        val host: String,
        val port: Int,
        /** "USB" | "Local Wi-Fi" | "Remote Relay" — surfaced in status pills. */
        val transport: String
    )

    /**
     * Best endpoint to dial right now, or null when nothing sensible exists.
     *
     * Priority (local mode):
     *   1. mDNS re-resolution of the PAIRED Mac — survives DHCP IP changes.
     *   2. USB loopback — ONLY while a cable bridge actually answers (the
     *      loopback trap: after a USB unplug, savedHost stays 127.0.0.1 and
     *      must not be hammered forever; without a bridge we fall back to the
     *      remembered LAN host, and if that is unknown we stop dialing and let
     *      the USB monitor re-detect the cable).
     *   3. Remembered LAN host.
     * Relay mode pins the saved Pinggy endpoint; a stale mDNS record must
     * never hijack a WAN session.
     */
    fun selectTarget(ctx: ReconnectContext): ReconnectTarget? {
        if (ctx.savedMode == "remote" && !ctx.savedHost.isNullOrBlank()) {
            return ReconnectTarget(ctx.savedHost, ctx.savedPort, "Remote Relay")
        }
        ctx.mdnsResolved?.let { mdns ->
            if (mdns.first.isNotBlank()) {
                return ReconnectTarget(mdns.first, mdns.second, transportFor(mdns.first, false))
            }
        }
        val lanFallback = ctx.savedWifiHost?.takeIf { it.isNotBlank() && it != ctx.savedHost }
        if (isLoopback(ctx.savedHost ?: "")) {
            return if (ctx.usbBridgeLive) {
                ReconnectTarget(ctx.savedHost!!, ctx.savedPort, "USB")
            } else if (lanFallback != null) {
                val port = ctx.savedPort.takeIf { it in 1..65535 } ?: DEFAULT_PORT
                ReconnectTarget(lanFallback, port, transportFor(lanFallback, false))
            } else {
                null // no cable bridge and no LAN memory — the USB monitor probes instead
            }
        }
        val host = ctx.savedHost?.takeIf { it.isNotBlank() } ?: return null
        return ReconnectTarget(host, ctx.savedPort, transportFor(host, false))
    }

    /** Human-facing transport label for a dialed host (status pill truth). */
    fun transportFor(host: String, forceRemote: Boolean): String = when {
        isLoopback(host) -> "USB"
        forceRemote -> "Remote Relay"
        isLocalLanHost(host) -> "Local Wi-Fi"
        else -> "Remote Relay"
    }

    const val DEFAULT_PORT = 54921

    fun isLoopback(host: String): Boolean =
        host == "127.0.0.1" || host == "localhost" || host == "::1"

    /**
     * RFC1918 site-local or mDNS (.local) host. Note the 172.16-31 second
     * octet — a naive startsWith("172.") misclassifies public Cloudflare
     * addresses (172.67.x.x) as Wi-Fi.
     */
    fun isLocalLanHost(host: String): Boolean {
        if (host.endsWith(".local")) return true
        val parts = host.split(".")
        if (parts.size != 4) return false
        val o = IntArray(2)
        for (i in 0..1) o[i] = parts[i].toIntOrNull() ?: return false
        return o[0] == 10 ||
            (o[0] == 192 && o[1] == 168) ||
            (o[0] == 172 && o[1] in 16..31)
    }

    /** Exponential backoff: 1.5x growth, hard cap. */
    fun nextBackoffMs(currentMs: Long): Long =
        ((currentMs * 3) / 2).coerceAtMost(MAX_BACKOFF_MS)
}

/**
 * Shared host/port sanitization for QR payloads and manual input. Fixed the
 * adversarial cases found in the stress suite: uppercase schemes, trailing
 * slashes, invalid port ranges, and IPv6 truncation.
 */
object EndpointParser {

    data class Parsed(val host: String, val port: Int)

    private val SCHEMES = listOf("tcp://", "https://", "http://", "ftps://", "ftp://")

    /**
     * Strips scheme prefixes (case-insensitive), trailing slashes, and any
     * embedded ":port". Bracketed IPv6 "[::1]:54921" keeps its full address;
     * bare IPv6 (multiple colons) is never split. Invalid ports fall back to
     * [defaultPort] instead of dialing nonsense.
     */
    fun sanitize(rawInput: String, defaultPort: Int = ReconnectPlanner.DEFAULT_PORT): Parsed {
        var raw = rawInput.trim()
        for (scheme in SCHEMES) {
            while (raw.length >= scheme.length &&
                raw.substring(0, scheme.length).equals(scheme, ignoreCase = true)
            ) {
                raw = raw.substring(scheme.length)
            }
        }
        raw = raw.trimEnd('/')

        var host = raw
        var port = defaultPort

        if (raw.startsWith("[") && raw.contains("]")) {
            // Bracketed IPv6 with optional :port suffix.
            val close = raw.indexOf(']')
            host = raw.substring(1, close)
            val suffix = raw.substring(close + 1)
            if (suffix.startsWith(":")) {
                port = suffix.substring(1).toIntOrNull()?.takeIf { it in 1..65535 } ?: defaultPort
            }
        } else if (raw.count { it == ':' } == 1) {
            val colon = raw.indexOf(':')
            host = raw.substring(0, colon)
            port = raw.substring(colon + 1).toIntOrNull()?.takeIf { it in 1..65535 } ?: defaultPort
        }
        // Bare IPv6 (more than one colon): keep the address whole, port default.

        return Parsed(host, port)
    }

    /** Rejects malformed manual/QR input before it reaches the socket layer. */
    fun isValidHost(host: String): Boolean {
        if (host.isBlank() || host.any { it.isWhitespace() } || host.contains('/') || host.contains("..")) {
            return false
        }
        if (host.all { it.isDigit() || it == '.' }) {
            val octets = host.split('.')
            return octets.size == 4 && octets.all { part ->
                part.isNotEmpty() && part.length <= 3 && (part.toIntOrNull() ?: -1) in 0..255
            }
        }
        // IPv6 literals keep their full form; DNS/mDNS/relay names allow the
        // underscore used by some Pinggy endpoints but no shell/URI delimiters.
        if (host.contains(':')) {
            val literal = host.substringBefore('%')
            val zone = host.substringAfter('%', "")
            return (zone.isEmpty() || zone.all { it.isLetterOrDigit() }) &&
                literal.all { it.isDigit() || it.lowercaseChar() in 'a'..'f' || it == ':' || it == '.' }
        }
        return host.length <= 253 && host.first().isLetterOrDigit() &&
            host.last().isLetterOrDigit() && host.all {
                it.isLetterOrDigit() || it == '.' || it == '-' || it == '_'
            }
    }

    /** Manual-input mode classification: non-local hosts are Remote Relay. */
    fun classifyMode(host: String): String =
        if (host.isBlank() ||
            ReconnectPlanner.isLoopback(host) ||
            ReconnectPlanner.isLocalLanHost(host)
        ) "" else "remote"
}
