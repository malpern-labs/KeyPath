import KeyPathCLI
import KeyPathCore

@main
struct CLIEntry {
    static func main() async throws {
        // Read-only commands such as pack show skip runtime bootstrap.
        // Reserve stdout for command output even in debug builds.
        AppLogger.shared.setConsoleLoggingEnabled(false)
        await KeyPathCLI.main()
    }
}
