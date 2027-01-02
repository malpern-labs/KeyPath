import Foundation

/// The one way KeyPath runs AppleScript: in a process of its own. `NSAppleScript` works only on the main
/// thread, so KeyPath could not respond, or start another script, until the script ended.
public enum AppleScriptRunner {
    public struct Failure: LocalizedError, Equatable {
        /// What the script or macOS said, without the position and number that `osascript` adds.
        /// Nil when it said nothing.
        public let message: String?
        public var errorDescription: String? {
            message
        }
    }

    /// Run a script file without changing it. Given the file itself, `osascript` saves the script's
    /// properties back into a compiled one, and an approval holds only for the file that was approved.
    public static func run(file path: String) async throws {
        try await run(source: "on run argv\nrun script (POSIX file (item 1 of argv))\nend run", arguments: [path])
    }

    /// Pass anything that varies as an argument, never inside `source`, which would run it.
    public static func run(source: String, arguments: [String] = []) async throws {
        // A day, because a script may be waiting for an answer in its own window.
        let result = try await SubprocessRunner.shared.run(
            KeyPathConstants.System.osascript, args: ["-e", source] + arguments, timeout: 24 * 60 * 60
        )
        if result.exitCode != 0 { throw Failure(message: message(in: result.stderr)) }
    }

    /// The error follows anything the script logged, and may have several lines.
    static func message(in stderr: String) -> String? {
        let message = stderr
            .replacing("\r", with: "\n")
            .replacing(#/(?s)^.*\d+:\d+: (execution|script|syntax) error: /#, with: "")
            .replacing(#/ \(-?\d+\)\s*$/#, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? nil : message
    }
}
