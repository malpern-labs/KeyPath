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

    @Option(help: ruleLayerHelp)
    var layer: String?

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

        if globals.dryRun {
            if let rule = await facade.showRule(input: input, layer: layer) {
                _ = try await facade.removeRemap(input: input, layer: layer, dryRun: true)
                CLIOutput.write(["wouldRemove": input, "exists": "true", "layer": rule.targetLayer], context: ctx) {
                    "Would remove rule: \(rule.input) → \(rule.action.displayName) (layer: \(rule.targetLayer))"
                }
            } else {
                throw await reportingMissingRule(input, layer: layer, otherLayers: facade.layers(withRuleFor: input), context: ctx)
            }
            return
        }

        guard let removed = try await facade.removeRemap(input: input, layer: layer) else {
            throw await reportingMissingRule(input, layer: layer, otherLayers: facade.layers(withRuleFor: input), context: ctx)
        }

        // Other layers can still have a rule for this key, so say which one went.
        CLIOutput.write(["removed": input, "layer": removed.layer], context: ctx) {
            "Removed mapping for '\(input)' (layer: \(removed.layer))"
        }

        try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config)
    }
}
