import Foundation
import AppKit

/// Represents an SSH target endpoint for Pinggy reverse tunnel forwarding.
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

/// Manages the background SSH reverse tunnel process to Pinggy, extracts dynamic
/// public host/port endpoints, handles connection fallbacks, and manages process lifecycles.
@MainActor
public final class PinggyTunnelManager: ObservableObject {
    public static let shared = PinggyTunnelManager()

    // MARK: - Published Properties
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var isConnecting: Bool = false
    @Published public private(set) var publicHost: String? = nil
    @Published public private(set) var publicPort: Int? = nil
    @Published public private(set) var statusMessage: String = "Stopped"
    @Published public private(set) var lastError: String? = nil
    public var onEndpointChanged: ((_ host: String?, _ port: Int?, _ active: Bool) -> Void)?

    // MARK: - Process & Stream State
    private var process: Process?
    private var stdoutPipe: Pipe?
    private var stdinPipe: Pipe?
    private var lineBuffer: String = ""
    private var targetIndex: Int = 0
    private var retryTimer: Timer?
    private var watchdogTimer: Timer?
    private var shouldRestartOnWake = false

    // Candidate targets in priority order (free.pinggy.io succeeds when a.pinggy.io is refused)
    private static let targets: [PinggyTarget] = [
        PinggyTarget(host: "free.pinggy.io", port: 443),
        PinggyTarget(host: "a.pinggy.io", port: 443),
        PinggyTarget(host: "free.pinggy.io", port: 22),
        PinggyTarget(host: "a.pinggy.io", port: 22)
    ]

    private init() {
        setupLifecycleObservers()
    }

    // MARK: - Lifecycle Observers
    private func setupLifecycleObservers() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopTunnel()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.shouldRestartOnWake = self.isRunning || self.isConnecting
                self.stopTunnelInternal()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if self.shouldRestartOnWake {
                    self.shouldRestartOnWake = false
                    self.restartTunnel()
                }
            }
        }
    }

    // MARK: - Public Control API
    public func startTunnel() {
        guard !isRunning && !isConnecting else { return }
        targetIndex = 0
        connectToCurrentTarget()
    }

    private var restartWorkItem: DispatchWorkItem?

    public func stopTunnel() {
        restartWorkItem?.cancel()
        restartWorkItem = nil
        retryTimer?.invalidate()
        retryTimer = nil
        watchdogTimer?.invalidate()
        watchdogTimer = nil

        stopTunnelInternal()
        statusMessage = "Tunnel stopped"
        lastError = nil
    }

    public func toggleTunnel() {
        if isRunning || isConnecting {
            stopTunnel()
        } else {
            startTunnel()
        }
    }

    public func restartTunnel() {
        stopTunnel()
        let item = DispatchWorkItem { [weak self] in
            self?.startTunnel()
        }
        restartWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    // MARK: - Process Execution & Target Fallback
    private func connectToCurrentTarget() {
        guard targetIndex < Self.targets.count else {
            statusMessage = "All tunnel endpoints failed. Retrying in 12s..."
            isConnecting = false
            scheduleRetry(seconds: 12.0)
            return
        }

        let target = Self.targets[targetIndex]
        isConnecting = true
        statusMessage = "Connecting to relay (\(target.host):\(target.port))..."

        ensureIdentityKey()
        let keyPath = resolvedKeyPath()
        let configDirectory = NSHomeDirectory() + "/.linktomac"
        try? FileManager.default.createDirectory(
            atPath: configDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let knownHostsPath = configDirectory + "/known_hosts"

        let proc = Process()
        let outPipe = Pipe()
        let inPipe = Pipe()

        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        var args = [
            "-tt",
            "-p", "\(target.port)",
            "-R0:localhost:54921",
            "\(target.user)@\(target.host)",
            // TOFU preserves usability on first connection while detecting a
            // changed relay host key on every later connection.
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "UserKnownHostsFile=\"\(knownHostsPath)\"",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ConnectTimeout=8"
        ]
        if let key = keyPath {
            args.append(contentsOf: ["-i", key])
        }

        proc.arguments = args
        proc.standardOutput = outPipe
        proc.standardError = outPipe
        proc.standardInput = inPipe

        self.process = proc
        self.stdoutPipe = outPipe
        self.stdinPipe = inPipe
        self.lineBuffer = ""

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let chunk = String(decoding: data, as: UTF8.self)
            Task { @MainActor in
                guard let self = self, handle === self.stdoutPipe?.fileHandleForReading else { return }
                self.handleIncomingOutput(chunk)
            }
        }

        proc.terminationHandler = { [weak self] terminatedProc in
            Task { @MainActor in
                guard let self = self, terminatedProc === self.process else { return }
                self.handleProcessExited(code: terminatedProc.terminationStatus)
            }
        }

        do {
            try proc.run()
            // 12-second watchdog timer: if target does not establish tunnel in time, try next
            watchdogTimer?.invalidate()
            watchdogTimer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self = self else { return }
                    if self.isConnecting && !self.isRunning {
                        print("[PinggyTunnelManager] Watchdog timeout connecting to \(target.host):\(target.port)")
                        self.targetIndex += 1
                        self.stopTunnelInternal()
                        self.connectToCurrentTarget()
                    }
                }
            }
        } catch {
            print("[PinggyTunnelManager] Failed to launch ssh process: \(error)")
            lastError = error.localizedDescription
            targetIndex += 1
            connectToCurrentTarget()
        }
    }

    private func handleIncomingOutput(_ chunk: String) {
        // Once an explicit tcp:// endpoint is locked for this ssh process,
        // stop re-scanning subsequent output so rolling buffer eviction never overwrites it.
        if isRunning, publicHost != nil, publicPort != nil { return }
        lineBuffer.append(chunk)
        if lineBuffer.count > 16 * 1024 {
            lineBuffer = String(lineBuffer.suffix(16 * 1024))
        }

        let cleanedBuffer = Self.stripAnsiCodes(lineBuffer)
        if let endpoint = Self.extractTunnelEndpoint(from: cleanedBuffer) {
            // The accumulated buffer keeps matching on every later stdout
            // chunk. Publish only a real transition, not the same endpoint
            // hundreds of times (which also re-renders every relay observer).
            let changed = !isRunning || publicHost != endpoint.host || publicPort != endpoint.port
            guard changed else { return }
            watchdogTimer?.invalidate()
            watchdogTimer = nil
            self.publicHost = endpoint.host
            self.publicPort = endpoint.port
            self.isRunning = true
            self.isConnecting = false
            self.statusMessage = "Relay Active: \(endpoint.host):\(endpoint.port)"
            self.lastError = nil
            print("[PinggyTunnelManager] Tunnel established successfully: \(endpoint.url)")
            onEndpointChanged?(endpoint.host, endpoint.port, true)
        }
    }

    private func handleProcessExited(code: Int32) {
        let wasRunning = isRunning
        let wasConnecting = isConnecting
        stopTunnelInternal()

        if wasRunning {
            statusMessage = "Tunnel dropped (exit \(code)). Reconnecting in 3s..."
            scheduleRetry(seconds: 3.0)
        } else if wasConnecting {
            print("[PinggyTunnelManager] Target \(targetIndex) failed with exit code \(code)")
            targetIndex += 1
            connectToCurrentTarget()
        }
    }

    private func stopTunnelInternal() {
        let wasActive = isRunning || publicHost != nil
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        try? stdoutPipe?.fileHandleForReading.close()
        try? stdinPipe?.fileHandleForWriting.close()
        if let proc = process, proc.isRunning {
            proc.terminate()
            let pid = proc.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
                if pid > 0 && proc.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
        process = nil
        stdoutPipe = nil
        stdinPipe = nil
        lineBuffer = ""
        isRunning = false
        isConnecting = false
        publicHost = nil
        publicPort = nil
        if wasActive {
            onEndpointChanged?(nil, nil, false)
        }
    }

    private func scheduleRetry(seconds: Double = 10.0) {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.startTunnel()
            }
        }
    }

    // MARK: - Identity Key Provisioning (Eliminates Password Prompt)
    // Use ONLY the dedicated LinkToMac identity key — never send the user's personal ~/.ssh keys to a third-party relay.
    private func resolvedKeyPath() -> String? {
        let fm = FileManager.default
        let dedicated = "\(NSHomeDirectory())/.linktomac/id_ed25519"
        return fm.fileExists(atPath: dedicated) ? dedicated : nil
    }

    private func ensureIdentityKey() {
        if resolvedKeyPath() != nil { return }
        let home = NSHomeDirectory()
        let dir = "\(home)/.linktomac"
        let keyPath = "\(dir)/id_ed25519"
        let fm = FileManager.default

        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        proc.arguments = ["-t", "ed25519", "-N", "", "-f", keyPath, "-q"]
        try? proc.run()
        proc.waitUntilExit()
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyPath)
    }

    // MARK: - VT100/ANSI Code Stripping & URL Parsing
    public static func stripAnsiCodes(_ input: String) -> String {
        // CSI sequences, OSC titles, 2-char Fe escapes (@-Z, \-_), DECSC/DECRC
        // style ESC+digit (=><), charset designations ESC ( 0 / ESC ) B, and CR.
        let pattern = #"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b[@-Z\\-_]|\x1b[0-9=><]|\x1b[()][0-9A-Za-z]|\r"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }

    public static func extractTunnelEndpoint(from text: String) -> (host: String, port: Int, url: String)? {
        let cleaned = stripAnsiCodes(text)

        // Matches both "tcp://<host>:<port>" and standard pinggy hostnames with ports.
        // (?!\d) rejects truncated ports (e.g. ":100000" must not read as ":10000").
        let pattern = #"(?:tcp:\/\/)?([a-zA-Z0-9_\-\.]+pinggy[a-zA-Z0-9_\-\.]*\.[a-z]{2,}|(?:[a-zA-Z0-9_\-]+\.)+[a-zA-Z]{2,}):([0-9]{2,5})(?!\d)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }

        let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
        let matches = regex.matches(in: cleaned, options: [], range: range)
        // Banner lines like "Connected to free.pinggy.io:443 via SSH" also match
        // the host:port shape, so prefer the explicit "tcp://" endpoint if present.
        // The banner line also arrives BEFORE the tcp:// forward line (the SSH
        // transport connects first), so a bare banner would otherwise be adopted
        // as the tunnel endpoint for the whole session. The reverse-tunnel
        // endpoint never equals a dial target (it is a per-session subdomain with
        // a random port), so exact dial targets are rejected outright.
        let eligible = matches.filter { m in
            guard let hostRange = Range(m.range(at: 1), in: cleaned),
                  let portRange = Range(m.range(at: 2), in: cleaned),
                  let port = Int(cleaned[portRange]) else { return true }
            let host = String(cleaned[hostRange])
            return !Self.targets.contains { $0.host == host && $0.port == port }
        }
        let match = eligible.first { m in
            guard let r = Range(m.range, in: cleaned) else { return false }
            return cleaned[r].hasPrefix("tcp://")
        } ?? eligible.first { m in
            guard let hostRange = Range(m.range(at: 1), in: cleaned) else { return false }
            return cleaned[hostRange].lowercased().contains("pinggy")
        }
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

        // Secondary fallback scanning for any explicit "tcp://" token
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
