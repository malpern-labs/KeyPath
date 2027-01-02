import Foundation
@preconcurrency import XCTest

/// `Scripts/lab/trial all` makes a virtual Mac. Whichever step fails, it says so and removes the Mac.
/// The lab here is a stand-in that only answers. It never runs a step's script, which would quit the real KeyPath.
final class LabTrialScriptTests: XCTestCase {
    func testEveryFailureIsReportedAndTheVirtualMacIsRemoved() throws {
        // What only that step's script, or that lab command, contains.
        let steps = [
            "create": "no Mac was made", "install-app": "install", "setup added": "fill", "installed-packs": "facts", "new.zip": "upgrade",
            "settings-launch-at-login-toggle": "launch at login"
        ]
        for (step, name) in steps {
            let (status, output, calls, history) = try runTrial(failing: step)
            XCTAssertNotEqual(status, 0, "\(step): \(output)")
            XCTAssertTrue(output.contains("FAILED: \(name)"), "\(step): \(output)")
            XCTAssertEqual(calls.filter { $0.hasPrefix("destroy") }, ["destroy cbx_0123456789ab"], "\(step): \(output)")
            XCTAssertTrue(output.contains("cleanup checked"), "\(step): \(output)")
            XCTAssertTrue(history.contains("FAILED \(name)") && history.contains("commit aaaa"), "\(step): \(history)")
        }
    }

    /// Parallels refuses a call now and then. That is the lab's trouble; any other failure is the trial's answer.
    func testOnlyTheKnownParallelsErrorIsTriedAgain() throws {
        let refused = try runTrial(failing: "new.zip", firstKeys: "PrlJob_GetRetCode: Invalid argument. An invalid argument was passed.")
        XCTAssertTrue(refused.output.contains("sending sequence 1 again"), refused.output)
        XCTAssertTrue(refused.output.contains("FAILED: upgrade"), "it should have gone on to the next step: \(refused.output)")

        let other = try runTrial(failing: "new.zip", firstKeys: "capture window is not focused")
        XCTAssertFalse(other.output.contains("again"), other.output)
        XCTAssertTrue(other.output.contains("FAILED: sending keys"), other.output)
    }

    /// A closed window or a shutdown ends the script with an exit code that can be 0. release.sh publishes what passed.
    func testAStoppedTrialIsNeverAPass() throws {
        for signal in ["TERM", "HUP"] {
            let stopped = try runTrial(failing: "stop \(signal)")
            XCTAssertNotEqual(stopped.status, 0, "\(signal): \(stopped.output)")
            XCTAssertTrue(stopped.history.contains("FAILED interrupted"), "\(signal): \(stopped.history)")
            XCTAssertFalse(stopped.history.contains("PASSED"), "\(signal): \(stopped.history)")
        }
    }

    private func runTrial(failing step: String, firstKeys error: String = "") throws -> (status: Int32, output: String, calls: [String], history: String) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("trial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let tools = directory.appendingPathComponent("bin"), lease = directory.appendingPathComponent("leases/cbx_0123456789ab")
        for folder in [tools, lease] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try write(#"""
        #!/bin/bash
        shift 3
        echo "$1 $2" >>"$FAKE/calls"
        answer() { echo "$1"; }
        case $1 in
            create)
                # The trial and its subshells, and nothing above them: that is the test itself.
                if [[ $FAILING == stop* ]]; then
                    pid=$PPID
                    while ps -o command= -p "$pid" | grep -q 'Scripts/lab/trial all'; do
                        up=$(ps -o ppid= -p "$pid" | tr -d ' '); kill -s "${FAILING#stop }" "$pid"; pid=$up
                    done
                fi
                answer "lease cbx_0123456789ab" ;;
            destroy) printf 'cleanup_result\t0\n' >"$FAKE/leases/$2/manifest.tsv" ;;
            run)
                script=$(echo "${!#}" | sed -E 's/^echo ([^ ]*) .*/\1/' | base64 -d)
                code=0; [[ $script != *"$FAILING"* ]] || code=1
                printf 'TRIAL-BEGIN\nrunning\nTRIAL-END %s\n' "$code"; exit 0 ;;
        esac
        [ "$1" != "$FAILING" ]
        """#, to: tools.appendingPathComponent("lab"))
        // Stands in for the web server that hands the new version over, and for waiting.
        try write("#!/bin/bash\nexec /bin/sleep 20\n", to: tools.appendingPathComponent("python3"))
        try write("#!/bin/bash\n", to: tools.appendingPathComponent("sleep"))
        let zip = directory.appendingPathComponent("KeyPath.zip")
        try Data("zip".utf8).write(to: zip)

        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [
            LintScanner.path("Scripts/lab/trial").path, "all", "--zip", zip.path, "--from", zip.path,
            "--commit", String(repeating: "a", count: 40)
        ]
        process.environment = [
            "PATH": "\(tools.path):/usr/bin:/bin", "HOME": directory.path, "FAKE": directory.path, "FAILING": step, "KEYS_ERROR": error,
            "KEYPATH_TRIAL_DIR": directory.appendingPathComponent("results").path,
            "KEYPATH_TRIAL_LAB": tools.appendingPathComponent("lab").path,
            "KEYPATH_TRIAL_LEASES": directory.appendingPathComponent("leases").path,
            // Sending keys is the lab's own script. Without it the trial could only fail there.
            "VM_LAB_RIG": tools.path
        ]
        try write(
            "#!/bin/bash\nif [ -n \"$KEYS_ERROR\" ] && [ ! -e \"$FAKE/refused\" ]; then touch \"$FAKE/refused\"; echo \"$KEYS_ERROR\"; exit 1; fi\nfor n in 1 2 3; do echo \"down $n 0x0\"; done\n",
            to: tools.appendingPathComponent("capture-key-sequence.sh")
        )
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let calls = try String(contentsOf: directory.appendingPathComponent("calls"), encoding: .utf8)
        let history = (try? String(contentsOf: directory.appendingPathComponent("history.tsv"), encoding: .utf8)) ?? "no history"
        return (process.terminationStatus, output, calls.split(separator: "\n").map(String.init), history)
    }

    private func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
