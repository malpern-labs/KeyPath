import Foundation
import XCTest

/// ADR-046: KeyPath reaches the engine only through the session worker's
/// owner-checked Unix-domain socket. Loopback TCP admitted every local process,
/// including other users and sandboxed apps, and a TCP fallback would talk to
/// whatever squats the old port. This keeps production code off TCP.
final class EngineTransportLintTests: XCTestCase {
    private static let tcpEnginePatterns = [
        #"KanataTCPClient\(\s*(host|port):"#,
        #"\.tcp\(host:"#,
        #"NWEndpoint\.Host\("#,
        #"isTCPPortResponding\("#,
        #"\b37001\b"#,
        #"--session-port"#,
        #"socket\s*\(\s*AF_INET"#,
    ]

    func testProductionCodeDoesNotReachTheEngineOverTCP() throws {
        try LintScanner.assertNone(
            Self.tcpEnginePatterns, in: ["Sources"],
            // The endpoint type defines the test-only TCP case, the client its
            // test-only initializer.
            except: ["KanataEngineEndpoint.swift", "KanataTCPClient.swift"],
            planted: [
                "let client = KanataTCPClient(port: port, timeout: 3.0)",
                "listener.start(endpoint: .tcp(host: \"127.0.0.1\", port: port))",
                "let host = NWEndpoint.Host(\"127.0.0.1\")",
                "await SystemStateProvider.shared.isTCPPortResponding(port: Int(report.tcpPort), timeoutMs: 300)",
                "let port = 37001",
                "\"--session-port\", String(port),",
                "let sock = socket(AF_INET, SOCK_STREAM, 0)",
            ],
            "Use KanataTCPClient(timeout:) or KanataEventListener.start(endpoint: .session) (ADR-046)."
        )
    }
}
