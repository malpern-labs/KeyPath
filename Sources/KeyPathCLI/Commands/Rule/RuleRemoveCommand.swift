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
            try await command.run(operation: operation)
        }
    }

    func run(operation: CLIConfigurationOperation, config: ConfigFacade? = nil) async throws {
        let ctx = globals.outputContext
        let facade = operation.rules

        let selected: CLIRuleDetail?
        do {
            selected = try await facade.removal(input: input, dryRun: globals.dryRun, repairOnly: !apply)
        } catch let invalid as any RuleEditFailure {
            let error = CLIError.ruleEdit(invalid)
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }
        guard let rule = selected else {
            let error = CLIError.notFound("Rule", query: input, listCommand: "keypath-cli rule list")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }
        if globals.dryRun {
            CLIOutput.write(["wouldRemove": input, "exists": "true"], context: ctx) {
                "Would remove rule: \(rule.input) → \(rule.action.displayName)"
            }
            return
        }

        CLIOutput.write(["removed": input], context: ctx) {
            "Removed mapping for '\(input)'"
        }

        try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config ?? operation.config)
    }
}
