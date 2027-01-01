import ArgumentParser
import Foundation
import KeyPathAppKit
import KeyPathCLISupport
import KeyPathRulesCore

struct CollectionDisable: AsyncParsableCommand, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "disable",
        abstract: "Disable a rule collection"
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var resolution: PackResolutionOptions

    @Argument(help: "Collection name or ID")
    var nameOrId: String

    @Flag(help: "Regenerate config and reload Kanata after saving")
    var apply: Bool = false

    mutating func run() async throws {
        let command = self
        try await CLIConfigurationOperation.run { operation in
            try await command.run(operation: operation)
        }
    }

    private func run(operation: CLIConfigurationOperation) async throws {
        let ctx = globals.outputContext
        let facade = operation.collections

        do {
            guard let name = try await operation.packs.setCollection(
                nameOrId: nameOrId, enabled: false, resolving: resolution.resolution(globals.onConflict, context: ctx)
            )?.name else {
                let candidates = await facade.loadRuleCollections().map(\.name)
                let suggestions = FuzzyMatch.suggestions(for: nameOrId, from: candidates)
                let error = CLIError.notFound("Collection", query: nameOrId, listCommand: "keypath-cli collection list", suggestions: suggestions)
                CLIOutput.writeError(error, context: ctx)
                throw error.code.exitCode
            }
            CLIOutput.write(["disabled": name], context: ctx) {
                "Disabled '\(name)'"
            }
        } catch {
            throw packFailure(error, context: ctx)
        }

        try await applyConfigurationOrHint(apply: apply, context: ctx, facade: operation.config)
    }
}
