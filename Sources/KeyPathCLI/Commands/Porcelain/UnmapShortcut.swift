import ArgumentParser
import Foundation

struct UnmapShortcut: AsyncParsableCommand, PreviewsChanges {
    static let configuration = CommandConfiguration(
        commandName: "unmap",
        abstract: "Remove a key mapping and apply (shortcut for 'rule remove --apply')",
        shouldDisplay: false
    )

    @OptionGroup var rule: RuleRemove

    mutating func run() async throws {
        rule.apply = true
        try await rule.run()
    }
}
