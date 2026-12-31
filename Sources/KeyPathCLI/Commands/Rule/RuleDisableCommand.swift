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
        guard let title = try await facade.disableRule(input: input) else {
            let error = CLIError.notFound("Rule", query: input, listCommand: "keypath-cli rule list")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        CLIOutput.write(["disabled": input, "title": title], context: ctx) {
            "Disabled '\(title)' (\(input))"
        }

        try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config)
    }
}
