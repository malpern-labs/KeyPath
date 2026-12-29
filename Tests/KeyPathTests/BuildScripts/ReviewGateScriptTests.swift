import Foundation
@preconcurrency import XCTest

/// Scripts/review-gate.sh must review what the branch would ship and pass only
/// on an explicit PASS verdict. Runs the real script in a scratch repository
/// with a stub `claude` on PATH.
final class ReviewGateScriptTests: XCTestCase {
    private var repo: URL!
    private var stubs: URL!

    private static var repositoryRoot: URL {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/", !FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            url.deleteLastPathComponent()
        }
        return url
    }

    @discardableResult
    private func run(_ executable: String, _ arguments: [String], env extra: [String: String] = [:]) throws -> (code: Int32, out: String, err: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = repo
        var env = ["PATH": "\(stubs.path):/usr/bin:/bin:/opt/homebrew/bin", "HOME": stubs.path,
                   "TMPDIR": stubs.path, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                   "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t", "GIT_CONFIG_NOSYSTEM": "1"]
        env.merge(extra) { $1 }
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }

    private func git(_ args: String...) throws {
        try run("/usr/bin/env", ["git"] + args)
    }

    private func gate(_ env: [String: String] = [:]) throws -> (code: Int32, out: String, err: String) {
        try run("/bin/bash", ["Scripts/review-gate.sh"], env: env)
    }

    private var reviewed: String {
        (try? String(contentsOf: stubs.appendingPathComponent("stdin.txt"), encoding: .utf8)) ?? ""
    }

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("review-gate-\(UUID().uuidString)")
        repo = root.appendingPathComponent("repo")
        stubs = root.appendingPathComponent("stubs")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stubs, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.repositoryRoot.appendingPathComponent("Scripts/review-gate.sh"),
                                         to: repo.appendingPathComponent("Scripts/review-gate.sh"))
        try FileManager.default.copyItem(at: Self.repositoryRoot.appendingPathComponent("Scripts/codex-review-state.jq"),
                                         to: repo.appendingPathComponent("Scripts/codex-review-state.jq"))
        // The stub records what it was asked to review and answers as told.
        let stub = stubs.appendingPathComponent("claude")
        try """
        #!/bin/bash
        printf '%s\\n' "$@" > "\(stubs.path)/arguments.txt"
        cat > "\(stubs.path)/stdin.txt"
        echo "Findings: none worth noting."
        [[ -n "${STUB_VERDICT:-}" ]] && echo "REVIEW-VERDICT: $STUB_VERDICT"
        exit "${STUB_EXIT:-0}"
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        for (name, body) in [
            ("codex", """
            [[ "$1" == exec && "$2" == --sandbox && "$3" == read-only && "$4" == --ephemeral && "$5" == --output-last-message ]] || exit 9
            cat > "$HOME/stdin.txt"
            printf '%s\\n' "$RESULT" > "$6"
            exit "${STUB_EXIT:-0}"
            """),
            ("gh", """
            echo "$*" >> "$HOME/statuses"
            if [[ "$2" == */git/refs ]]; then
                mkdir "$HOME/claim" || exit 1
                if [[ -n "$DELAYED" ]]; then echo "$DELAYED" > "$HOME/history"; fi
                exit
            fi
            if [[ "$4" == DELETE ]]; then rmdir "$HOME/claim"; exit; fi
            if [[ "$2" == --paginate ]]; then
                if [[ -n "$HISTORY" ]]; then printf '%s\\n' "$HISTORY"; exit; fi
                if [[ -f "$HOME/history" ]]; then cat "$HOME/history"; else echo '[]'; fi
                exit
            fi
            [[ "${GH_EXIT:-0}" == 0 ]] || exit "$GH_EXIT"
            printf '[{"state":"%s","context":"keypath/codex-review","creator":{"id":290917},"description":"%s"}]\\n' \\
                "${6#state=}" "${8#description=}" > "$HOME/latest"
            if [[ -f "$HOME/history" ]]; then cat "$HOME/history" >> "$HOME/latest"; fi
            mv "$HOME/latest" "$HOME/history"
            """)
        ] {
            let file = stubs.appendingPathComponent(name)
            try ("#!/bin/bash\n" + body).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try git("init", "-q", "-b", "master")
        try "base\n".write(to: repo.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        try git("add", "-A")
        try git("commit", "-q", "-m", "base")
        try git("update-ref", "refs/remotes/origin/master", "HEAD")
        try git("checkout", "-q", "-b", "feature")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: repo.deletingLastPathComponent())
    }

    private func commitChange() throws {
        try "committed change\n".write(to: repo.appendingPathComponent("committed.txt"), atomically: true, encoding: .utf8)
        try git("add", "-A")
        try git("commit", "-q", "-m", "change", "-m", "KeyPath-Review: Codex")
    }

    private func codex(_ result: String, exit: String = "0", publishExit: String = "0") throws -> Int32 {
        try run("/bin/bash", ["Scripts/review-gate.sh", "--codex", "--publish"],
                env: ["RESULT": result, "STUB_EXIT": exit, "GH_EXIT": publishExit]).code
    }

    func testCodexPinsAndPublishesReviewedCommit() throws {
        try commitChange()
        let head = try run("/usr/bin/git", ["rev-parse", "HEAD"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(try codex("REVIEW-VERDICT: PASS"), 0)
        XCTAssertTrue(reviewed.contains(head))
        XCTAssertNotEqual(try codex("REVIEW-VERDICT: PASS"), 0)
        let statuses = try String(contentsOf: stubs.appendingPathComponent("statuses"), encoding: .utf8)
        XCTAssertTrue(statuses.contains("statuses/\(head)"))
        XCTAssertTrue(statuses.contains("state=pending"))
        XCTAssertTrue(statuses.contains("state=success"))
    }

    func testCodexRejectsOverlappingReviewsAndStaleStatusAcrossPages() throws {
        try commitChange()
        let base = try run("/usr/bin/git", ["rev-parse", "origin/master"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = #"[{"state":"pending","context":"keypath/codex-review","creator":{"id":290917},"description":"Codex review from \#(base)"}]"#
        let success = pending.replacingOccurrences(of: "pending", with: "success")
        for history in [pending, success + "\n" + pending + "\n" + pending, success.replacingOccurrences(of: base, with: "old") + "\n" + pending] {
            let result = try run("/bin/bash", ["Scripts/review-gate.sh", "--codex", "--publish"],
                                 env: ["HISTORY": history, "RESULT": "REVIEW-VERDICT: PASS"])
            XCTAssertNotEqual(result.code, 0)
            XCTAssertTrue(result.err.contains(history == pending ? "found pending" : "found blocked"), result.err)
            XCTAssertTrue(reviewed.isEmpty)
        }
    }

    func testWorkflowsUsePinnedValidatorEvenWhenCheckoutChangesIt() throws {
        let validator = "Scripts/codex-review-state.jq"
        let pin = try run("/usr/bin/git", ["hash-object", validator]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        try "error(\"changed\")".write(to: repo.appendingPathComponent(validator), atomically: true, encoding: .utf8)
        for workflow in ["ci", "claude-code-review"] {
            let path = Self.repositoryRoot.appendingPathComponent(".github/workflows/\(workflow).yml")
            let source = try String(contentsOf: path, encoding: .utf8)
            XCTAssertTrue(source.contains("git cat-file blob \(pin)"))
            XCTAssertFalse(source.contains("-f \(validator)"))
        }
        let original = try run("/usr/bin/git", ["cat-file", "blob", pin])
        XCTAssertEqual(original.code, 0)
        XCTAssertFalse(original.out.contains("changed"))
    }

    func testNoLateCodexPublicationOnClaudeHeadOrEmptyChange() throws {
        try "change".write(to: repo.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        try git("commit", "-am", "Ordinary review")
        XCTAssertEqual(try codex("REVIEW-VERDICT: PASS"), 1)
        try git("restore", "--source=origin/master", "README")
        try git("commit", "-am", "Revert", "-m", "KeyPath-Review: Codex")
        XCTAssertEqual(try codex("REVIEW-VERDICT: PASS"), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stubs.appendingPathComponent("statuses").path))
    }

    func testMissingCodexStatusBlocksOnlyOptedInCommits() throws {
        for (required, expected) in [("true", "missing"), ("false", "absent")] {
            let result = try run("/bin/bash", ["-c", "echo '[]' | jq -ers --argjson required \(required) --arg base test -f Scripts/codex-review-state.jq"])
            XCTAssertEqual(result.code, 0)
            XCTAssertEqual(result.out, expected + "\n")
        }
    }

    func testQueueRechecksEveryHeadIncludingEarlierEntries() throws {
        let workflow = try String(contentsOf: Self.repositoryRoot.appendingPathComponent(".github/workflows/ci.yml"), encoding: .utf8)
        let start = try XCTUnwrap(workflow.range(of: "validator=$(mktemp)"))
        let end = try XCTUnwrap(workflow.range(of: "done <<< \"$merges\""))
        let script = "set -euo pipefail\n" + workflow[start.lowerBound ..< end.upperBound]
        let base = try run("/usr/bin/git", ["rev-parse", "master"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        let env = ["GITHUB_REPOSITORY": "test", "BASE_SHA": base]
        try commitChange()
        try git("checkout", "-b", "another", "master")
        try "two".write(to: repo.appendingPathComponent("second"), atomically: true, encoding: .utf8)
        try git("add", "second")
        try git("commit", "-m", "second")
        try git("checkout", "-b", "queue", "master")
        try git("merge", "--no-ff", "another", "-m", "first merge")
        let first = try run("/bin/bash", ["-c", script], env: env)
        XCTAssertEqual(first.code, 0, first.err)
        XCTAssertTrue(first.out.contains("absent"))
        try git("merge", "--no-ff", "feature", "-m", "second merge")
        let result = try run("/bin/bash", ["-c", script], env: env)
        XCTAssertNotEqual(result.code, 0)
        XCTAssertTrue(result.out.contains("absent") && result.out.contains("missing"), result.out + result.err)
    }

    func testDelayedPublisherCannotInvalidateCompletedReview() throws {
        try commitChange()
        let base = try run("/usr/bin/git", ["rev-parse", "origin/master"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = #"[{"state":"pending","context":"keypath/codex-review","creator":{"id":290917},"description":"Codex review from \#(base)"}]"#
        let completed = pending.replacingOccurrences(of: "pending", with: "success") + "\n" + pending
        let result = try run("/bin/bash", ["Scripts/review-gate.sh", "--codex", "--publish"],
                             env: ["DELAYED": completed, "RESULT": "REVIEW-VERDICT: PASS"])
        XCTAssertEqual(result.code, 1)
        XCTAssertTrue(result.err.contains("found success"), result.err)
        let calls = try String(contentsOf: stubs.appendingPathComponent("statuses"), encoding: .utf8)
        XCTAssertFalse(calls.contains("state=pending"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stubs.appendingPathComponent("claim").path))
    }

    func testCodexFailsClosed() throws {
        try commitChange()
        for result in [
            "",
            "  REVIEW-VERDICT: FAIL\nREVIEW-VERDICT: PASS",
            "CONFIRMED: bug\nREVIEW-VERDICT: PASS",
            "REVIEW-VERDICT: FAIL",
            "REVIEW-VERDICT: FAIL\nREVIEW-VERDICT: PASS",
            "REVIEW-VERDICT: PASS\nmore"
        ] {
            XCTAssertEqual(try codex(result), 1)
            try FileManager.default.removeItem(at: stubs.appendingPathComponent("history"))
        }
        XCTAssertEqual(try codex("REVIEW-VERDICT: PASS", exit: "3"), 1)
        try FileManager.default.removeItem(at: stubs.appendingPathComponent("history"))
        XCTAssertEqual(try codex("REVIEW-VERDICT: PASS", publishExit: "2"), 1)
        try "dirty".write(to: repo.appendingPathComponent("new"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try codex("REVIEW-VERDICT: PASS"), 1)
        let statuses = try String(contentsOf: stubs.appendingPathComponent("statuses"), encoding: .utf8)
        XCTAssertTrue(statuses.contains("state=failure"))
        XCTAssertFalse(statuses.contains("state=success"))
    }

    func testPassesOnlyOnAnExplicitPassVerdictAndRunsTwice() throws {
        try commitChange()
        for _ in 0 ..< 2 { // the old fixed mktemp name collided on the second run
            let result = try gate(["STUB_VERDICT": "PASS"])
            XCTAssertEqual(result.code, 0, result.err)
        }
        XCTAssertTrue(reviewed.contains("committed change"), reviewed)
    }

    func testHeadlessReviewDoesNotPersistAChat() throws {
        try commitChange()
        let result = try gate(["STUB_VERDICT": "PASS"])
        XCTAssertEqual(result.code, 0, result.err)
        let arguments = try String(contentsOf: stubs.appendingPathComponent("arguments.txt"), encoding: .utf8)
        XCTAssertTrue(arguments.split(separator: "\n").contains("--no-session-persistence"))
    }

    func testAConfirmedFindingFailsTheGate() throws {
        try commitChange()
        XCTAssertEqual(try gate(["STUB_VERDICT": "FAIL"]).code, 1)
    }

    func testAReviewWithoutAVerdictFailsTheGate() throws {
        try commitChange()
        let result = try gate()
        XCTAssertEqual(result.code, 1)
        XCTAssertTrue(result.err.contains("no REVIEW-VERDICT line"), result.err)
    }

    func testAReviewThatDidNotCompleteFailsTheGate() throws {
        try commitChange()
        XCTAssertEqual(try gate(["STUB_VERDICT": "PASS", "STUB_EXIT": "3"]).code, 1)
    }

    func testUncommittedAndUntrackedWorkIsReviewed() throws {
        try "edited\n".write(to: repo.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        try "brand new\n".write(to: repo.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try gate(["STUB_VERDICT": "PASS"]).code, 0)
        XCTAssertTrue(reviewed.contains("edited"), reviewed)
        XCTAssertTrue(reviewed.contains("brand new"), reviewed)
    }

    func testNothingToReviewNeverAsksTheReviewer() throws {
        let result = try gate(["STUB_VERDICT": "FAIL"])
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.out.contains("no branch or working-tree diff"), result.out)
        XCTAssertEqual(reviewed, "")
    }
}
