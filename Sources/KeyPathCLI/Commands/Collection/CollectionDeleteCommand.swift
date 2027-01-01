import ArgumentParser
import Foundation
import KeyPathAppKit
import KeyPathCLISupport
import KeyPathRulesCore

struct CollectionDelete: AsyncParsableCommand, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a rule collection"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Collection name or ID to delete")
    var nameOrId: String

    @Flag(help: "Skip confirmation (required for non-interactive)")
    var force: Bool = false

    mutating func run() async throws {
        let command = self
        try await CLIConfigurationOperation.run { operation in
            try await command.run(operation: operation)
        }
    }

    func run(operation: CLIConfigurationOperation) async throws {
        let ctx = globals.outputContext
        let deleted: String?
        do {
            deleted = try await operation.packs.deleteCollection(nameOrId: nameOrId)
        } catch {
            throw packFailure(error, context: ctx)
        }
        guard deleted != nil else {
            let candidates = await operation.collections.loadRuleCollections().map(\.name)
            let suggestions = FuzzyMatch.suggestions(for: nameOrId, from: candidates)
            let error = CLIError.notFound("Collection", query: nameOrId, listCommand: "keypath-cli collection list", suggestions: suggestions)
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        CLIOutput.write(["deleted": nameOrId], context: ctx) {
            "Deleted collection: \(nameOrId)"
        }
        try await applyConfigurationOrHint(apply: false, context: ctx, facade: operation.config)
    }
}
