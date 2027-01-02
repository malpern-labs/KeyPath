import Foundation
@testable import KeyPathCore
import XCTest

final class AppleScriptRunnerTests: XCTestCase {
    /// An approval holds for the file's contents, and `osascript` saves properties back into a compiled script.
    func testRunningACompiledScriptDoesNotChangeIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AppleScriptRunnerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("counter.scpt")
        let compiled = try await SubprocessRunner.shared.run(
            "/usr/bin/osacompile", args: ["-o", script.path, "-e", "property n : 0", "-e", "set n to n + 1", "-e", "error \"n is \" & n"]
        )
        XCTAssertEqual(compiled.exitCode, 0, compiled.stderr)
        let before = try Data(contentsOf: script)

        for _ in 1 ... 2 {
            do {
                try await AppleScriptRunner.run(file: script.path)
                XCTFail("The script's error was lost")
            } catch let failure as AppleScriptRunner.Failure {
                XCTAssertEqual(failure.message, "n is 1")
            }
        }
        XCTAssertEqual(try Data(contentsOf: script), before)
    }

    func testAnArgumentIsNotRunAsScript() async throws {
        let text = #"" & (error "ran") & ""#
        do {
            try await AppleScriptRunner.run(source: "on run argv\nset passed to item 1 of argv\nerror passed\nend run", arguments: [text])
            XCTFail("The script's error was lost")
        } catch let failure as AppleScriptRunner.Failure {
            XCTAssertEqual(failure.message, text)
        }
    }

    /// Copied from osascript.
    func testErrorsAreShownWithoutTheirPosition() {
        let message = AppleScriptRunner.message(in:)
        XCTAssertEqual(message("7:53: execution error: Nope (42)\n"), "Nope")
        XCTAssertEqual(message("/a b/s.applescript:19:20: script error: Expected expression, etc. but found end of line. (-2741)\n"),
                       "Expected expression, etc. but found end of line.")
        XCTAssertEqual(message("a line it logged\n7:53: execution error: User canceled. (-128)\n"), "User canceled.")
        XCTAssertEqual(message("7:53: execution error: one\rtwo (3)\n"), "one\ntwo")
        XCTAssertEqual(message("7:53: execution error: first\nsecond\n (-2700)\n"), "first\nsecond")
        XCTAssertNil(message(""))
    }

    /// `NSAppleScript` holds up the whole app until its script ends.
    func testEveryAppleScriptRunsInItsOwnProcess() throws {
        let found = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [
            #"\bNSAppleScript\("#, #"\bOSAScript\("#, #"System\.osascript\b"#
        ]).filter { !$0.hasPrefix("Sources/KeyPathCore/AppleScriptRunner.swift:") }
        XCTAssertEqual(found, [], "Run AppleScript with AppleScriptRunner")
    }
}
