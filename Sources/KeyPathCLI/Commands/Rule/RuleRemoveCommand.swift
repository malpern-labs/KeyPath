import ArgumentParser
import Foundation
import KeyPathCLISupport
import KeyPathRulesCore

struct RuleRemove: AsyncParsableCommand, PreviewsChanges, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Remove a key remapping"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Input key to remove mapping for")
    var input: String

    @Flag(help: "Regenerate config and reload Kanata after saving")
    var apply: Bool = false

    mutating func run() async throws {
        let command = self
        try await CLIConfigurationOperation.run { operation in
            try await command.run(facade: operation.rules, config: operation.config)
        }
    }

    func run(facade: RulesFacade, config: ConfigFacade) async throws {
        let ctx = globals.outputContext

        try await config.recoverInterruptedWrite(dryRun: globals.dryRun)

        let rule = await facade.showRule(input: input)
        if globals.dryRun {
            if let rule {
                CLIOutput.write(["wouldRemove": input, "exists": "true", "layer": rule.targetLayer], context: ctx) {
                    "Would remove rule: \(rule.input) → \(rule.action.displayName) (layer: \(rule.targetLayer))"
                }
            } else {
                let error = CLIError.notFound("Rule", query: input, listCommand: "keypath-cli rule list")
                CLIOutput.writeError(error, context: ctx)
                throw error.code.exitCode
            }
            return
        }

        let removed = try await facade.removeRemap(input: input)
        if !removed {
            let error = CLIError.notFound("Rule", query: input, listCommand: "keypath-cli rule list")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        // Other layers can still have a rule for this key, so say which one went.
        let layer = rule?.targetLayer ?? RuleCollectionLayer.base.kanataName
        CLIOutput.write(["removed": input, "layer": layer], context: ctx) {
            "Removed mapping for '\(input)' (layer: \(layer))"
        }

        try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config)
    }
}
