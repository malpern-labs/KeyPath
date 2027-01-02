import ArgumentParser
import Foundation
import KeyPathCLISupport
import KeyPathRulesCore

struct CollectionCreate: AsyncParsableCommand, PreviewsChanges, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create a new rule collection"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Name for the new collection")
    var name: String

    @Option(help: "Category (custom, productivity, navigation, layers, accessibility, experimental)")
    var category: String?

    @Option(help: "Short description of the collection")
    var summary: String?

    mutating func run() async throws {
        let ctx = globals.outputContext

        let command = self
        let collection = try await CLIConfigurationOperation.edit(dryRun: globals.dryRun) {
            try await $0.collections.createCollection(
                name: command.name, category: command.category, summary: command.summary, dryRun: command.globals.dryRun
            )
        }
        if globals.dryRun {
            let preview = ["name": name, "category": category ?? "custom", "summary": summary ?? ""]
            CLIOutput.write(preview, context: ctx) {
                "Would create collection: \(name)"
            }
            return
        }

        CLIOutput.write(collection, context: ctx) {
            "Created collection: \(collection.name) (id: \(collection.id))"
        }
    }
}
