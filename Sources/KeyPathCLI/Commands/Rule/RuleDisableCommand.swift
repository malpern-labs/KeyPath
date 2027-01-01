import ArgumentParser
import Foundation
import KeyPathCLISupport
import KeyPathRulesCore

struct RuleDisable: AsyncParsableCommand, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "disable",
        abstract: "Disable a custom rule"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Input key of the rule to disable")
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

        try await config.recoverInterruptedWrite()
        guard let change = try await facade.disableRule(input: input, layer: layer) else {
            throw await reportingMissingRule(input, layer: layer, otherLayers: facade.layers(withRuleFor: input), context: ctx)
        }

        CLIOutput.write(["disabled": input, "title": change.title, "layer": change.layer], context: ctx) {
            "Disabled '\(change.title)' (\(input), layer: \(change.layer))"
        }

        try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config)
    }
}
