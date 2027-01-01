import ArgumentParser
import Foundation
import KeyPathAppKit
import KeyPathCLISupport
import KeyPathRulesCore

struct LayerRename: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rename",
        abstract: "Rename a layer (moves its collections and custom rules)"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Current layer name")
    var name: String

    @Argument(help: "New layer name")
    var newName: String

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
            change = try await operation.packs.renameLayer(name, to: newName)
        } catch {
            throw packFailure(error, context: ctx)
        }
        guard change.collections + change.rules > 0 else {
            let error = CLIError.notFound("Layer", query: name, listCommand: "keypath-cli layer list")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        CLIOutput.write(["oldName": name, "newName": newName, "collectionsUpdated": "\(change.collections)", "rulesUpdated": "\(change.rules)"], context: ctx) {
            "Renamed layer '\(name)' → '\(newName)' (collections: \(change.collections), custom rules: \(change.rules))"
        }
        try await applyConfigurationOrHint(apply: false, context: ctx, facade: operation.config)
    }
}
