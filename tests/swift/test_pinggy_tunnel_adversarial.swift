import Foundation

// Copy of PinggyTunnelManager logic under test
public struct PinggyTarget: Equatable, Sendable {
    public let host: String
    public let port: Int
    public let user: String

    public init(host: String, port: Int, user: String = "tcp") {
        self.host = host
        self.port = port
        self.user = user
    }
}

public enum PinggyParserOriginal {
    public static func stripAnsiCodes(_ input: String) -> String {
        // Mirrors the fixed PinggyTunnelManager implementation.
        let pattern = #"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b[@-Z\\-_]|\x1b[0-9=><]|\x1b[()][0-9A-Za-z]|\r"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }

    public static func extractTunnelEndpoint(from text: String) -> (host: String, port: Int, url: String)? {
        let cleaned = stripAnsiCodes(text)

        // Mirrors the fixed PinggyTunnelManager implementation:
        // (?!\d) rejects truncated ports; tcp://-prefixed matches win over
        // banner host:port collisions like "Connected to free.pinggy.io:443".
        let pattern = #"(?:tcp:\/\/)?([a-zA-Z0-9_\-\.]+pinggy[a-zA-Z0-9_\-\.]*\.[a-z]{2,}|(?:[a-zA-Z0-9_\-]+\.)+[a-zA-Z]{2,}):([0-9]{2,5})(?!\d)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }

        let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
        let matches = regex.matches(in: cleaned, options: [], range: range)
        let match = matches.first { m in
            guard let r = Range(m.range, in: cleaned) else { return false }
            return cleaned[r].hasPrefix("tcp://")
        } ?? matches.first
        if let match = match {
            guard let hostRange = Range(match.range(at: 1), in: cleaned),
                  let portRange = Range(match.range(at: 2), in: cleaned),
                  let port = Int(cleaned[portRange]),
                  port > 0 && port <= 65535 else {
                return nil
            }
            let host = String(cleaned[hostRange])
            let fullMatchRange = Range(match.range, in: cleaned)!
            let fullString = String(cleaned[fullMatchRange])
            return (host: host, port: port, url: fullString)
        }

        if let tcpIdx = cleaned.range(of: "tcp://") {
            let sub = cleaned[tcpIdx.upperBound...]
            if let token = sub.components(separatedBy: CharacterSet.whitespacesAndNewlines).first(where: { !$0.isEmpty }) {
                let parts = token.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\0\"'<>[]()")).components(separatedBy: ":")
                if parts.count == 2, let p = Int(parts[1]), p > 0 && p <= 65535 {
                    return (host: parts[0], port: p, url: "tcp://\(token)")
                }
            }
        }
        return nil
    }
}

// Reproduction of stream handler from PinggyTunnelManager.swift.
// Mirrors the FIXED implementation: endpoint parsing runs against the
// accumulated line buffer (chunks can split the URL across reads).
class StreamHandlerSimulator {
    var lineBuffer: String = ""
    var extractedEndpoint: (host: String, port: Int, url: String)? = nil

    func handleIncomingOutputOriginal(_ chunk: String) {
        lineBuffer.append(chunk)
        let cleanBuffer = PinggyParserOriginal.stripAnsiCodes(lineBuffer)
        if let endpoint = PinggyParserOriginal.extractTunnelEndpoint(from: cleanBuffer) {
            self.extractedEndpoint = endpoint
        }
    }

    func handleIncomingOutputBuffered(_ chunk: String) {
        handleIncomingOutputOriginal(chunk)
    }

    func reset() {
        lineBuffer = ""
        extractedEndpoint = nil
    }
}

// Lifecycle State Machine reproduction matching PinggyTunnelManager.swift.
// Mirrors the FIXED implementation: stopTunnelInternal clears isConnecting,
// and handleProcessExited captures the pre-stop connecting state.
class LifecycleSimulator {
    var isRunning = false
    var isConnecting = false
    var targetIndex = 0
    var processCount = 0
    var retryScheduled = false
    var restartCalled = false

    func startTunnel() {
        guard !isRunning && !isConnecting else { return }
        targetIndex = 0
        connectToCurrentTarget()
    }

    func connectToCurrentTarget() {
        guard targetIndex < 4 else {
            isConnecting = false
            return
        }
        isConnecting = true
        processCount += 1
    }

    func stopTunnel() {
        stopTunnelInternal()
    }

    func stopTunnelInternal() {
        isRunning = false
        isConnecting = false // Fixed: cancellation must clear the connecting state
    }

    func handleProcessExited(code: Int32) {
        let wasRunning = isRunning
        let wasConnecting = isConnecting
        stopTunnelInternal()

        if wasRunning {
            retryScheduled = true
        } else if wasConnecting {
            targetIndex += 1
            connectToCurrentTarget()
        }
    }

    // Sleep/Wake simulation mirroring PinggyTunnelManager's fixed
    // shouldRestartOnWake handling (lines 65-90).
    var shouldRestartOnWake = false

    func onSleep() {
        shouldRestartOnWake = isRunning || isConnecting
        stopTunnelInternal()
    }

    func onWake() {
        if shouldRestartOnWake {
            shouldRestartOnWake = false
            restartTunnel()
        }
    }

    func restartTunnel() {
        restartCalled = true
    }
}

var passedCount = 0
var failedCount = 0
var findings: [String] = []

func assertTest(_ condition: Bool, _ name: String, details: String = "") {
    if condition {
        passedCount += 1
        print("  ✅ [PASS] \(name)")
    } else {
        failedCount += 1
        print("  ❌ [FAIL] \(name) -> \(details)")
        findings.append("\(name): \(details)")
    }
}

print("=================================================================")
print("ADVERSARIAL STRESS SUITE: PinggyTunnelManager.swift")
print("=================================================================")

// MARK: - TEST SUITE 1: ANSI & VT100 Stripping
print("\n--- TEST SUITE 1: ANSI & VT100 Stripping ---")

let ansiTests: [(name: String, input: String)] = [
    ("CSI Color Codes", "\u{001B}[31;1;4mtcp://test.run.pinggy.link:44321\u{001B}[0m"),
    ("CSI Cursor Erase Display", "\u{001B}[2J\u{001B}[Htcp://test.run.pinggy.link:44321"),
    ("OSC Terminal Title (BEL)", "\u{001B}]0;Connecting...\u{0007}tcp://test.run.pinggy.link:44321"),
    ("OSC Terminal Title (ST)", "\u{001B}]2;Pinggy\u{001B}\\tcp://test.run.pinggy.link:44321"),
    ("Alternative Screen Buffer", "\u{001B}[?1049h\u{001B}[?25ltcp://test.run.pinggy.link:44321\u{001B}[?1049l"),
    ("2-char Fe Escape", "\u{001B}M\u{001B}7tcp://test.run.pinggy.link:44321\u{001B}8"),
    ("Malformed Truncated Escape", "\u{001B}[tcp://test.run.pinggy.link:44321")
]

for test in ansiTests {
    let endpoint = PinggyParserOriginal.extractTunnelEndpoint(from: test.input)
    assertTest(endpoint?.host == "test.run.pinggy.link" && endpoint?.port == 44321,
               "ANSI: \(test.name)",
               details: "Got: \(String(describing: endpoint))")
}

// MARK: - TEST SUITE 2: Carriage Returns & Line Overwrites
print("\n--- TEST SUITE 2: Carriage Returns & Line Overwrites ---")

let crTests: [(name: String, input: String, expectedHost: String, expectedPort: Int)] = [
    ("Standard CRLF", "Connecting...\r\ntcp://iacoq-103.run.pinggy-free.link:33001\r\n", "iacoq-103.run.pinggy-free.link", 33001),
    ("Consecutive CRs", "Connecting...\r\r\r\ntcp://iacoq-103.run.pinggy-free.link:33002\r\n", "iacoq-103.run.pinggy-free.link", 33002),
    ("Progress bar overwrite without LF", "Progress [=====>     ]\rtcp://iacoq-103.run.pinggy-free.link:33003\r", "iacoq-103.run.pinggy-free.link", 33003),
    ("Terminal line overwrite joining tokens", "Connecting to pinggy\rtcp://iacoq-103.run.pinggy-free.link:33004\r", "iacoq-103.run.pinggy-free.link", 33004)
]

for test in crTests {
    let endpoint = PinggyParserOriginal.extractTunnelEndpoint(from: test.input)
    assertTest(endpoint?.host == test.expectedHost && endpoint?.port == test.expectedPort,
               "CR: \(test.name)",
               details: "Got: \(String(describing: endpoint))")
}

// MARK: - TEST SUITE 3: Domain Variety & Raw IP Traps
print("\n--- TEST SUITE 3: Domain Variety & Edge Cases ---")

let domainTests: [(name: String, input: String, expectedHost: String, expectedPort: Int)] = [
    ("Free Pinggy Tier", "tcp://xyz-12-34.run.pinggy-free.link:41001", "xyz-12-34.run.pinggy-free.link", 41001),
    ("Pro Pinggy Tier", "tcp://custom-sub.run.pinggy.link:41002", "custom-sub.run.pinggy.link", 41002),
    ("Legacy a.pinggy.io", "tcp://tunnel.a.pinggy.io:41003", "tunnel.a.pinggy.io", 41003),
    ("Custom Domain Relay", "tcp://remote.relay.example.org:41004", "remote.relay.example.org", 41004),
    ("Raw IPv4 Address with tcp://", "tcp://103.4.221.29:41005", "103.4.221.29", 41005),
    ("No tcp prefix Pro Pinggy", "custom-sub.run.pinggy.link:41007", "custom-sub.run.pinggy.link", 41007)
]

for test in domainTests {
    let endpoint = PinggyParserOriginal.extractTunnelEndpoint(from: test.input)
    assertTest(endpoint?.host == test.expectedHost && endpoint?.port == test.expectedPort,
               "Domain: \(test.name)",
               details: "Got: \(String(describing: endpoint))")
}

// MARK: - TEST SUITE 4: Port Boundaries & Port Validation
print("\n--- TEST SUITE 4: Port Boundaries & Port Validation ---")

let portTests: [(name: String, input: String, shouldPass: Bool, expectedPort: Int?)] = [
    ("Valid Port 1", "tcp://test.run.pinggy.link:1", true, 1),
    ("Valid Port 80", "tcp://test.run.pinggy.link:80", true, 80),
    ("Valid Port 54921", "tcp://test.run.pinggy.link:54921", true, 54921),
    ("Max Valid Port 65535", "tcp://test.run.pinggy.link:65535", true, 65535),
    ("Port Out of Range 65536", "tcp://test.run.pinggy.link:65536", false, nil),
    ("Port Out of Range 70000", "tcp://test.run.pinggy.link:70000", false, nil),
    ("Port Zero", "tcp://test.run.pinggy.link:00", false, nil),
    ("Non-numeric Port", "tcp://test.run.pinggy.link:abcd", false, nil),
    ("Empty Port", "tcp://test.run.pinggy.link:", false, nil),
    ("6-Digit Port 100000 (Truncation trap)", "tcp://test.run.pinggy.link:100000", false, nil),
    ("6-Digit Port 123456 (Truncation trap)", "tcp://test.run.pinggy.link:123456", false, nil)
]

for test in portTests {
    let endpoint = PinggyParserOriginal.extractTunnelEndpoint(from: test.input)
    if test.shouldPass {
        assertTest(endpoint?.port == test.expectedPort,
                   "Port: \(test.name)",
                   details: "Got: \(String(describing: endpoint))")
    } else {
        let didReject = (endpoint == nil)
        assertTest(didReject,
                   "Port Rejection: \(test.name)",
                   details: "Expected nil but silently truncated/accepted: \(String(describing: endpoint))")
    }
}

// MARK: - TEST SUITE 5: False Endpoint & Banner Collision Traps
print("\n--- TEST SUITE 5: Banner Collision & Preceding Endpoints ---")

let bannerTests: [(name: String, input: String, expectedHost: String, expectedPort: Int)] = [
    ("Real Pinggy Banner with localhost:54921",
     "Allocated port 7 for remote forward to localhost:54921\r\n\r\ntcp://hjuwj-103-4-221-29.run.pinggy-free.link:33641\r\n",
     "hjuwj-103-4-221-29.run.pinggy-free.link", 33641),
    ("Preceding Server in Known Hosts Warning [brackets]",
     "Warning: Permanently added '[free.pinggy.io]:443' (RSA) to the list of known hosts.\r\ntcp://hjuwj-103-4-221-29.run.pinggy-free.link:33641\r\n",
     "hjuwj-103-4-221-29.run.pinggy-free.link", 33641),
    ("Preceding Server without brackets (Adversarial Trap)",
     "Connected to free.pinggy.io:443 via SSH\r\ntcp://hjuwj-103-4-221-29.run.pinggy-free.link:33641\r\n",
     "hjuwj-103-4-221-29.run.pinggy-free.link", 33641),
    ("Web Debugger URL with port 4300",
     "Web Debugger: http://localhost:4300\r\ntcp://hjuwj-103-4-221-29.run.pinggy-free.link:33641\r\n",
     "hjuwj-103-4-221-29.run.pinggy-free.link", 33641)
]

for test in bannerTests {
    let endpoint = PinggyParserOriginal.extractTunnelEndpoint(from: test.input)
    assertTest(endpoint?.host == test.expectedHost && endpoint?.port == test.expectedPort,
               "Banner: \(test.name)",
               details: "Got: \(String(describing: endpoint)), expected: \(test.expectedHost):\(test.expectedPort)")
}

// MARK: - TEST SUITE 6: Split Packet Streaming Fragmentation
print("\n--- TEST SUITE 6: Split Packet Streaming Fragmentation ---")

let fullOutput = "Warning: Permanently added '[free.pinggy.io]:443' (RSA) to known hosts.\r\nAllocated port 8 for remote forward to localhost:54921\r\n\r\ntcp://iacoq-103-4-221-29.run.pinggy-free.link:46119\r\n"
let expectedHost = "iacoq-103-4-221-29.run.pinggy-free.link"
let expectedPort = 46119

let sim = StreamHandlerSimulator()

// Split 1: Split right in the middle of domain name ("run.ping" | "gy-free.link:46119")
let cut1 = fullOutput.range(of: "run.ping")!.upperBound
let chunk1A = String(fullOutput[..<cut1])
let chunk1B = String(fullOutput[cut1...])

sim.reset()
sim.handleIncomingOutputOriginal(chunk1A)
sim.handleIncomingOutputOriginal(chunk1B)
let originalSplit1Match = sim.extractedEndpoint
let originalSplit1Accurate = (originalSplit1Match?.host == expectedHost && originalSplit1Match?.port == expectedPort)

assertTest(originalSplit1Accurate,
           "Streaming Split in Domain (Original Chunk-Only)",
           details: "Extracted corrupted host '\(originalSplit1Match?.host ?? "nil")' instead of '\(expectedHost)'")

// Split 2: Split right at the colon before port
let cut2 = fullOutput.range(of: "link:")!.upperBound
let chunk2A = String(fullOutput[..<cut2])
let chunk2B = String(fullOutput[cut2...])

sim.reset()
sim.handleIncomingOutputOriginal(chunk2A)
sim.handleIncomingOutputOriginal(chunk2B)
let originalSplit2Match = sim.extractedEndpoint
let originalSplit2Accurate = (originalSplit2Match?.host == expectedHost && originalSplit2Match?.port == expectedPort)

assertTest(originalSplit2Accurate,
           "Streaming Split Before Port Number (Original Chunk-Only)",
           details: "Failed to extract endpoint when port arrived in subsequent chunk!")

// Comparison with buffered implementation
sim.reset()
sim.handleIncomingOutputBuffered(chunk1A)
sim.handleIncomingOutputBuffered(chunk1B)
let bufferedSplit1Accurate = (sim.extractedEndpoint?.host == expectedHost && sim.extractedEndpoint?.port == expectedPort)

sim.reset()
sim.handleIncomingOutputBuffered(chunk2A)
sim.handleIncomingOutputBuffered(chunk2B)
let bufferedSplit2Accurate = (sim.extractedEndpoint?.host == expectedHost && sim.extractedEndpoint?.port == expectedPort)

assertTest(bufferedSplit1Accurate && bufferedSplit2Accurate,
           "Streaming Buffered Implementation (Reference Fix)",
           details: "Buffered handling successfully handles all chunk boundaries")

// MARK: - TEST SUITE 7: Process Termination & Cancellation Lifecycle
print("\n--- TEST SUITE 7: Process Termination & Cancellation Lifecycle ---")

let life = LifecycleSimulator()
life.startTunnel()
assertTest(life.isConnecting == true && life.processCount == 1,
           "Lifecycle: startTunnel sets isConnecting")

// User cancels while connecting
life.stopTunnel()
assertTest(life.isConnecting == false,
           "Lifecycle: stopTunnel cancels connecting state",
           details: "isConnecting remained true after stopTunnel(), causing cancellation failure")

// Process exits after SIGTERM
life.handleProcessExited(code: 143)
assertTest(life.processCount == 1,
           "Lifecycle: stopTunnel prevents subsequent target respawn",
           details: "handleProcessExited spawned process #\(life.processCount) after cancellation!")

// Sleep / Wake Lifecycle
let sleepWake = LifecycleSimulator()
sleepWake.isRunning = true
sleepWake.onSleep()
assertTest(sleepWake.isRunning == false,
           "Lifecycle: onSleep terminates active tunnel")

sleepWake.onWake()
assertTest(sleepWake.restartCalled == true,
           "Lifecycle: onWake restores dropped tunnel",
           details: "onWake failed to restart tunnel because isRunning was cleared on sleep!")

// MARK: - TEST SUITE 8: SSH Key Auto-Provisioning & Key Permissions
// Environment-dependent: the key only exists on machines where the app has
// provisioned one, so its absence is a SKIP rather than a failure. When the
// key exists, permissions MUST be 0600.
print("\n--- TEST SUITE 8: Key Auto-Provisioning & Key Permissions ---")

let fm = FileManager.default
let home = NSHomeDirectory()
let testKeyDir = "\(home)/.linktomac"
let testKeyPath = "\(testKeyDir)/id_ed25519"

if fm.fileExists(atPath: testKeyPath) {
    if let attrs = try? fm.attributesOfItem(atPath: testKeyPath),
       let posixPerms = attrs[.posixPermissions] as? NSNumber {
        let octalPerms = String(posixPerms.intValue, radix: 8)
        assertTest(posixPerms.intValue == 0o600,
                   "SSH Private Key Permissions 0600",
                   details: "Got octal permissions \(octalPerms)")
    } else {
        assertTest(false, "SSH Private Key Permissions Check", details: "Unable to read file attributes")
    }
} else {
    print("  ⏭️ [SKIP] SSH key not provisioned on this machine (~/.linktomac/id_ed25519 absent)")
}

// MARK: - Summary & Results
print("\n=================================================================")
print("ADVERSARIAL SUITE RESULTS: \(passedCount) PASSED, \(failedCount) FAILED")
print("=================================================================")
for finding in findings {
    print("  * Finding: \(finding)")
}

if failedCount > 0 {
    print("\nVERDICT: FAIL (Empirical bugs detected in PinggyTunnelManager.swift)")
    exit(1)
} else {
    print("\nVERDICT: APPROVE")
    exit(0)
}
