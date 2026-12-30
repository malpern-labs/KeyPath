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
            try await command.run(operation: operation)
        }
    }

    func run(operation: CLIConfigurationOperation, config: ConfigFacade? = nil) async throws {
        let ctx = globals.outputContext
        let facade = operation.rules

        let disabled: String?
        do {
            disabled = try await facade.disableRule(input: input, repairOnly: !apply)
        } catch let invalid as any RuleEditFailure {
            let error = CLIError.ruleEdit(invalid)
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }
        guard let title = disabled else {
            let error = CLIError.notFound("Rule", query: input, listCommand: "keypath-cli rule list")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        CLIOutput.write(["disabled": input, "title": title], context: ctx) {
            "Disabled '\(title)' (\(input))"
        }

        try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config ?? operation.config)
    }
}
