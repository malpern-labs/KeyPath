import ArgumentParser
import Foundation

struct RemapShortcut: AsyncParsableCommand, PreviewsChanges {
    static let configuration = CommandConfiguration(
        commandName: "remap",
        abstract: "Create or modify a key remapping (shortcut for 'rule add')",
        shouldDisplay: false
    )

    /// Parsed as part of this command, so `rule add` gets every option it declares.
    @OptionGroup var rule: RuleAdd

    mutating func run() async throws {
        try await rule.run()
    }
}
