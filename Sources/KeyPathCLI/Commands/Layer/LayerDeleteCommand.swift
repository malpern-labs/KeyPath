import ArgumentParser
import Foundation
import KeyPathAppKit
import KeyPathCLISupport
import KeyPathRulesCore

struct LayerDelete: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a layer with its collections and custom rules"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Layer name to delete")
    var name: String

    mutating func run() async throws {
        let command = self
        try await CLIConfigurationOperation.run { operation in
            try await command.run(operation: operation)
        }
    }

    func run(operation: CLIConfigurationOperation) async throws {
        let ctx = globals.outputContext
        let change: CLILayerChange
        do {
            change = try await operation.packs.deleteLayer(name)
        } catch {
            throw packFailure(error, context: ctx)
        }
        guard change.collections + change.rules > 0 else {
            let error = CLIError.notFound("Layer", query: name, listCommand: "keypath-cli layer list")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        CLIOutput.write(["deleted": name, "collectionsRemoved": "\(change.collections)", "rulesRemoved": "\(change.rules)"], context: ctx) {
            "Deleted layer '\(name)' (collections: \(change.collections), custom rules: \(change.rules))"
        }
        try await applyConfigurationOrHint(apply: false, context: ctx, facade: operation.config)
    }
}
