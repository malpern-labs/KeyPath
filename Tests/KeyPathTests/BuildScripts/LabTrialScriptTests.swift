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
            let (status, output, calls) = try runTrial(failing: step)
            XCTAssertNotEqual(status, 0, "\(step): \(output)")
            XCTAssertTrue(output.contains("FAILED: \(name)"), "\(step): \(output)")
            XCTAssertEqual(calls.filter { $0.hasPrefix("destroy") }, ["destroy cbx_0123456789ab"], "\(step): \(output)")
            XCTAssertTrue(output.contains("cleanup checked"), "\(step): \(output)")
        }
    }

    private func runTrial(failing step: String) throws -> (status: Int32, output: String, calls: [String]) {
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
            create) answer "lease cbx_0123456789ab" ;;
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
            "PATH": "\(tools.path):/usr/bin:/bin", "HOME": directory.path, "FAKE": directory.path, "FAILING": step,
            "KEYPATH_TRIAL_DIR": directory.appendingPathComponent("results").path,
            "KEYPATH_TRIAL_LAB": tools.appendingPathComponent("lab").path,
            "KEYPATH_TRIAL_LEASES": directory.appendingPathComponent("leases").path,
            // Sending keys is the lab's own script. Without it the trial could only fail there.
            "VM_LAB_RIG": tools.path
        ]
        try write("#!/bin/bash\nfor n in 1 2 3; do echo \"down $n 0x0\"; done\n", to: tools.appendingPathComponent("capture-key-sequence.sh"))
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let calls = try String(contentsOf: directory.appendingPathComponent("calls"), encoding: .utf8)
        return (process.terminationStatus, output, calls.split(separator: "\n").map(String.init))
    }

    private func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
