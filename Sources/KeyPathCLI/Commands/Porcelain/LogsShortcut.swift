import ArgumentParser
import Foundation

struct LogsShortcut: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "logs",
        abstract: "Show app logs (shortcut for 'service logs')",
        shouldDisplay: false
    )

    @OptionGroup var logs: ServiceLogs

    mutating func run() async throws {
        try await logs.run()
    }
}
