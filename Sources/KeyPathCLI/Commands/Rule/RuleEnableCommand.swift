import ArgumentParser
import Foundation
import KeyPathCLISupport
import KeyPathRulesCore

struct RuleEnable: AsyncParsableCommand, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "enable",
        abstract: "Enable a custom rule"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Input key of the rule to enable")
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

        try await config.recoverInterruptedWrite()
        let enabled = try await reportingRuleConflicts(context: ctx) { try await facade.enableRule(input: input) }
        guard let title = enabled else {
            let error = CLIError.notFound("Rule", query: input, listCommand: "keypath-cli rule list")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        CLIOutput.write(["enabled": input, "title": title], context: ctx) {
            "Enabled '\(title)' (\(input))"
        }

        try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config)
    }
}
