import Foundation
import XCTest

/// Network sometimes never calls back. A continuation that only its callback can resume then
/// waits for good, so code that talks to Network waits with `OneAnswer`. This is a reminder, not
/// proof: it finds the usual ways to wait, in the files that use Network or the engine client.
final class NetworkWaitLintTests: XCTestCase {
    /// How many continuations each file may make, and why.
    private let allowed = [
        "OneAnswer.swift": 1, // The shared wait itself.
        "KanataTCPClient+Connection.swift": 1, // Waiting for a turn, which another request gives.
    ]

    func testCodeThatUsesNetworkWaitsWithOneAnswer() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var found: [String: Int] = [:]
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("import Network\n") || text.contains("NWConnection") || file.lastPathComponent.hasPrefix("KanataTCPClient") else { continue }
            let count = try text.matches(of: Regex("with(Checked|Unsafe)(Throwing)?Continuation|Async(Throwing)?Stream|DispatchSemaphore")).count
            if count > 0 { found[file.lastPathComponent] = count }
        }
        XCTAssertEqual(found, allowed, "Wait for a Network callback with OneAnswer, so that the wait always ends.")
    }
}
