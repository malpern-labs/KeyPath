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
            try await command.run(operation: operation)
        }
    }

    private func run(operation: CLIConfigurationOperation) async throws {
        let ctx = globals.outputContext
        let facade = operation.rules

        let enabled: String?
        do {
            enabled = try await facade.enableRule(input: input) { rules in
                try await operation.config.validateCandidate(rules)
            }
        } catch let invalid as EnsureValidationError {
            let error = CLIError.validation(invalid.localizedDescription, hint: "Nothing was written.")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        } catch let collision as CLICollectionConflictError {
            let error = CLIError.conflict(
                collision.description,
                hint: "Turn off the conflicting mapping first. Nothing was written.",
                details: [collision.explanation]
            )
            CLIOutput.writeError(error, context: ctx)
            throw CLIExitCode.conflict.exitCode
        }
        guard let title = enabled else {
            let error = CLIError.notFound("Rule", query: input, listCommand: "keypath-cli rule list")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        CLIOutput.write(["enabled": input, "title": title], context: ctx) {
            "Enabled '\(title)' (\(input))"
        }

        try await applyConfigurationOrHint(apply: apply, context: ctx, facade: operation.config)
    }
}
