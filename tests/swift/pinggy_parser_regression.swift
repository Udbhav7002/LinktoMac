import Foundation

// Regression tests for PinggyTunnelManager's endpoint parser.
//
// This file is compiled TOGETHER WITH THE REAL SOURCE (see scripts/run_swift_tests.sh
// or `make test-swift`):
//
//   swiftc -o <bin> \
//     allcode/LinkToMac-macOS/Sources/LinkToMac/PinggyTunnelManager.swift \
//     tests/swift/pinggy_parser_regression.swift
//
// so every case below exercises the shipping implementation, not a copy.
// Cases originate from tests/adversarial_m1/test_pinggy_tunnel_adversarial.swift
// and pin empirically broken behaviors: ANSI-contaminated output, banner
// collisions with the localhost forward line, silent port truncation, and
// carriage-return line overwrites.

var passed = 0
var failed = 0

func check(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if condition {
        passed += 1
        print("  ✅ [PASS] \(name)")
    } else {
        failed += 1
        print("  ❌ [FAIL] \(name) -> \(detail())")
    }
}

@main
struct PinggyParserRegression {
    @MainActor
    static func main() {
        print("=================================================================")
        print("REGRESSION SUITE: PinggyTunnelManager parser (real source)")
        print("=================================================================")

        // MARK: ANSI / VT100 stripping

        print("\n--- ANSI stripping ---")
        let ansiCases: [(String, String, String)] = [
            ("CSI color codes",
             "\u{001b}[31;1;4mtcp://x.run.pinggy.link:44321\u{001b}[0m",
             "tcp://x.run.pinggy.link:44321"),
            ("CSI erase display + cursor home",
             "\u{001b}[2J\u{001b}[Htcp://x.run.pinggy.link:44321",
             "tcp://x.run.pinggy.link:44321"),
            ("OSC title (BEL terminator)",
             "\u{001b}]0;Connecting...\u{0007}tcp://x.run.pinggy.link:44321",
             "tcp://x.run.pinggy.link:44321"),
            ("OSC title (ST terminator)",
             "\u{001b}]2;Pinggy\u{001b}\\tcp://x.run.pinggy.link:44321",
             "tcp://x.run.pinggy.link:44321"),
            ("alt screen + hide cursor",
             "\u{001b}[?1049h\u{001b}[?25ltcp://x.run.pinggy.link:44321\u{001b}[?1049l",
             "tcp://x.run.pinggy.link:44321"),
            ("2-char escapes",
             "\u{1b}M\u{1b}7tcp://x.run.pinggy.link:44321\u{1b}8",
             "tcp://x.run.pinggy.link:44321"),
            ("carriage returns removed",
             "Connecting...\rtcp://x.run.pinggy.link:44321\r",
             "Connecting...tcp://x.run.pinggy.link:44321")
        ]
        for (name, input, expected) in ansiCases {
            let got = PinggyTunnelManager.stripAnsiCodes(input)
            check(got == expected, "ANSI: \(name)", "got \(String(describing: got))")
        }

        // MARK: Domain variety & raw IPs

        print("\n--- Domain variety ---")
        let domainCases: [(String, String, Int)] = [
            ("tcp://xyz-12-34.run.pinggy-free.link:41001", "xyz-12-34.run.pinggy-free.link", 41001),
            ("tcp://custom-sub.run.pinggy.link:41002", "custom-sub.run.pinggy.link", 41002),
            ("tcp://tunnel.a.pinggy.io:41003", "tunnel.a.pinggy.io", 41003),
            ("tcp://remote.relay.example.org:41004", "remote.relay.example.org", 41004),
            ("tcp://103.4.221.29:41005", "103.4.221.29", 41005),
            ("custom-sub.run.pinggy.link:41007", "custom-sub.run.pinggy.link", 41007)
        ]
        for (input, host, port) in domainCases {
            let ep = PinggyTunnelManager.extractTunnelEndpoint(from: input)
            check(ep?.host == host && ep?.port == port, "Domain: \(input)",
                  "got \(String(describing: ep)), want \(host):\(port)")
        }

        // MARK: Banner collisions

        print("\n--- Banner collisions ---")
        let bannerCases: [(String, String, Int)] = [
            ("Allocated port 7 for remote forward to localhost:54921\r\n\r\ntcp://hjuwj-103.run.pinggy-free.link:33641\r\n",
             "hjuwj-103.run.pinggy-free.link", 33641),
            ("Warning: Permanently added '[free.pinggy.io]:443' (RSA) to the list of known hosts.\r\ntcp://hjuwj-103.run.pinggy-free.link:33641\r\n",
             "hjuwj-103.run.pinggy-free.link", 33641),
            ("Connected to free.pinggy.io:443 via SSH\r\ntcp://hjuwj-103.run.pinggy-free.link:33641\r\n",
             "hjuwj-103.run.pinggy-free.link", 33641),
            ("Web Debugger: http://localhost:4300\r\ntcp://hjuwj-103.run.pinggy-free.link:33641\r\n",
             "hjuwj-103.run.pinggy-free.link", 33641)
        ]
        for (input, host, port) in bannerCases {
            let ep = PinggyTunnelManager.extractTunnelEndpoint(from: input)
            check(ep?.host == host && ep?.port == port, "Banner case",
                  "got \(String(describing: ep)), want \(host):\(port)")
        }

        // MARK: Banner-only output must never be adopted as the endpoint.
        // The ssh transport banner ("Connected to <target>:<port> via SSH")
        // arrives BEFORE the tcp:// forward line and matches the host:port
        // shape; accepting it publishes the dial target itself as the "tunnel"
        // (and publishes it early, before the real endpoint is known). The
        // shipping parser rejects exact dial targets outright.
        print("\n--- Banner-only dial-target rejection ---")
        let bannerOnlyCases = [
            "Connected to free.pinggy.io:443 via SSH\r\n",
            "Connected to a.pinggy.io:443 via SSH\r\n",
            "Connected to free.pinggy.io:22 via SSH\r\n",
            "Warning: Permanently added '[a.pinggy.io]:443' (RSA) to the list of known hosts.\r\nConnected to a.pinggy.io:443 via SSH\r\n",
            "Connecting to free.pinggy.io (free.pinggy.io:443)\r\n"
        ]
        for input in bannerOnlyCases {
            check(PinggyTunnelManager.extractTunnelEndpoint(from: input) == nil,
                  "Banner-only rejected: \(input.replacingOccurrences(of: "\r\n", with: " | ").trimmingCharacters(in: .whitespaces))",
                  "dial target accepted as tunnel endpoint")
        }

        // Split arrival: banner chunk alone (buffered, endpoint not yet known)
        // then the real tcp:// line — parser must not lock onto the banner and
        // must still find the real endpoint once it arrives.
        print("\n--- Banner-then-endpoint arrival order ---")
        let bannerChunk = "Connected to free.pinggy.io:443 via SSH\r\n"
        check(PinggyTunnelManager.extractTunnelEndpoint(from: bannerChunk) == nil,
              "First chunk (banner only) yields no endpoint",
              "premature endpoint from banner")
        let secondChunk = bannerChunk + "tcp://hjuwj-103.run.pinggy-free.link:33641\r\n"
        let epAfter = PinggyTunnelManager.extractTunnelEndpoint(from: secondChunk)
        check(epAfter?.host == "hjuwj-103.run.pinggy-free.link" && epAfter?.port == 33641,
              "Second chunk (banner + tcp://) resolves real endpoint",
              "got \(String(describing: epAfter))")

        // MARK: Port bounds

        print("\n--- Port bounds ---")
        let validPorts: [String: Int] = [
            "tcp://test.run.pinggy.link:1": 1,
            "tcp://test.run.pinggy.link:80": 80,
            "tcp://test.run.pinggy.link:54921": 54921,
            "tcp://test.run.pinggy.link:65535": 65535
        ]
        for (input, port) in validPorts {
            check(PinggyTunnelManager.extractTunnelEndpoint(from: input)?.port == port,
                  "Port accepted: \(input)", "wrong port")
        }
        let invalidPorts = [
            "tcp://test.run.pinggy.link:65536",
            "tcp://test.run.pinggy.link:70000",
            "tcp://test.run.pinggy.link:00",
            "tcp://test.run.pinggy.link:abcd",
            "tcp://test.run.pinggy.link:",
            "tcp://test.run.pinggy.link:100000",
            "tcp://test.run.pinggy.link:123456"
        ]
        for input in invalidPorts {
            check(PinggyTunnelManager.extractTunnelEndpoint(from: input) == nil,
                  "Port rejected: \(input)", "silently accepted/truncated")
        }

        // MARK: CR line overwrites

        print("\n--- CR line overwrites ---")
        let crCases: [(String, String, Int)] = [
            ("Connecting...\r\ntcp://iacoq-103.run.pinggy-free.link:33001\r\n", "iacoq-103.run.pinggy-free.link", 33001),
            ("Connecting...\r\r\r\ntcp://iacoq-103.run.pinggy-free.link:33002\r\n", "iacoq-103.run.pinggy-free.link", 33002),
            ("Progress [=====>     ]\rtcp://iacoq-103.run.pinggy-free.link:33003\r", "iacoq-103.run.pinggy-free.link", 33003),
            ("Connecting to pinggy\rtcp://iacoq-103.run.pinggy-free.link:33004\r", "iacoq-103.run.pinggy-free.link", 33004)
        ]
        for (input, host, port) in crCases {
            let ep = PinggyTunnelManager.extractTunnelEndpoint(from: input)
            check(ep?.host == host && ep?.port == port, "CR case",
                  "got \(String(describing: ep)), want \(host):\(port)")
        }

        print("\n=================================================================")
        print("REGRESSION RESULTS: \(passed) PASSED, \(failed) FAILED")
        print("=================================================================")
        exit(failed == 0 ? 0 : 1)
    }
}
