import ArgumentParser
import Foundation
import KeyPathCLISupport
import KeyPathCore
import KeyPathRulesCore

struct RuleEnsure: AsyncParsableCommand, PreviewsChanges, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "ensure",
        abstract: "Ensure a rule exists with the given mapping (idempotent)"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Input key (omit when using --from-file)")
    var input: String?

    @Argument(help: "Output key (omit when using --from-file)")
    var output: String?

    @Option(help: "Hold output for tap-hold")
    var hold: String?

    @Option(name: .customLong("tap-timeout"), help: "Tap-hold timeout in ms (default: 200)")
    var tapTimeout: Int = 200

    @Option(name: .customLong("from-file"), help: "JSON file with array of rules to ensure (batch mode)")
    var fromFile: String?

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

        if let fromFile {
            try await runBatch(file: fromFile, facade: facade, ctx: ctx, operation: operation)
        } else {
            guard let input, let output else {
                let error = CLIError.validation(
                    "Missing required arguments: <input> <output>",
                    hint: "Provide input and output keys, or use --from-file for batch mode"
                )
                CLIOutput.writeError(error, context: ctx)
                throw error.code.exitCode
            }
            let spec = EnsureSpec(input: input, output: output, hold: hold, timeout: tapTimeout)
            let (rows, revision) = try await ensure([spec], facade: facade)
            let result = rows[0]

            CLIOutput.write(result, context: ctx) {
                switch result.action {
                case "unchanged":
                    "Rule '\(result.input) → \(result.output)' already matches — no change"
                case "would-create":
                    "Would create rule: \(result.input) → \(result.output)"
                case "would-update":
                    "Would update rule: \(result.input) → \(result.output)"
                case "created":
                    "Created rule: \(result.input) → \(result.output)"
                case "updated":
                    "Updated rule: \(result.input) → \(result.output)"
                default:
                    "\(result.action): \(result.input) → \(result.output)"
                }
            }

            if shouldApplyOrHint(changed: result.action == "created" || result.action == "updated") {
                try await applyConfigurationOrHint(apply: apply, context: ctx, facade: operation.config.checking(revision))
            }
        }
    }

    private func runBatch(file: String, facade: RulesFacade, ctx: OutputContext, operation: CLIConfigurationOperation) async throws {
        let path = (file as NSString).expandingTildeInPath
        guard let data = FileManager.default.contents(atPath: path) else {
            let error = CLIError.validation("Cannot read file: '\(file)'")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        let specs: [EnsureSpec]
        do {
            specs = try JSONDecoder().decode([EnsureSpec].self, from: data)
        } catch {
            let cliError = CLIError.validation(
                "Invalid JSON in '\(file)'",
                hint: "Expected array of {\"input\": \"...\", \"output\": \"...\", \"hold\": \"...\", \"timeout\": 200}"
            )
            CLIOutput.writeError(cliError, context: ctx)
            throw cliError.code.exitCode
        }

        let (results, revision) = try await ensure(specs, facade: facade)

        let batchResult = CLIBatchEnsureResult(
            total: results.count,
            created: results.filter { $0.action == "created" || $0.action == "would-create" }.count,
            updated: results.filter { $0.action == "updated" || $0.action == "would-update" }.count,
            unchanged: results.filter { $0.action == "unchanged" }.count,
            rules: results
        )

        CLIOutput.write(batchResult, context: ctx) {
            var lines = ["Batch ensure: \(batchResult.total) rules processed"]
            if batchResult.created > 0 {
                let verb = globals.dryRun ? "would create" : "created"
                lines.append("  \(verb): \(batchResult.created)")
            }
            if batchResult.updated > 0 {
                let verb = globals.dryRun ? "would update" : "updated"
                lines.append("  \(verb): \(batchResult.updated)")
            }
            if batchResult.unchanged > 0 {
                lines.append("  unchanged: \(batchResult.unchanged)")
            }
            return lines.joined(separator: "\n")
        }

        let hadChanges = results.contains { $0.action == "created" || $0.action == "updated" }
        if !results.isEmpty, shouldApplyOrHint(changed: hadChanges) {
            try await applyConfigurationOrHint(apply: apply, context: ctx, facade: operation.config.checking(revision))
        }
    }

    func shouldApplyOrHint(changed: Bool) -> Bool {
        // A prior save may still need an explicit reload after a failure.
        !globals.dryRun && (changed || apply)
    }

    private func ensure(_ specs: [EnsureSpec], facade: RulesFacade) async throws -> ([CLIEnsureResult], CustomRulesStore.Revision) {
        let edit: RulesFacade.EnsureResult
        do {
            edit = try await facade.ensureForCommand(specs, dryRun: globals.dryRun)
        } catch let KeyPathError.configuration(.validationFailed(errors)) {
            let error = CLIError.validation(errors.joined(separator: " "))
            CLIOutput.writeError(error, context: globals.outputContext)
            throw error.code.exitCode
        } catch let conflict as CLICollectionConflictError {
            let error = CLIError.conflict(conflict.description, hint: "Choose another key or disable the owning collection. Nothing was written.", details: [conflict.explanation])
            CLIOutput.writeError(error, context: globals.outputContext)
            throw CLIExitCode.conflict.exitCode
        } catch let conflict as CLIConflictError {
            let error = CLIError.conflict(conflict.description, hint: "Check for duplicate rules, shifted actions, device overrides, pack ownership or a legacy shortcut note. Nothing was written.")
            CLIOutput.writeError(error, context: globals.outputContext)
            throw CLIExitCode.conflict.exitCode
        }
        let rows = zip(specs, edit.changes).map { spec, change in
            let action = switch change {
            case .created: globals.dryRun ? "would-create" : "created"
            case .updated: globals.dryRun ? "would-update" : "updated"
            case .unchanged: "unchanged"
            }
            return CLIEnsureResult(input: spec.input, output: spec.output, action: action)
        }
        return (rows, edit.revision)
    }
}

private struct CLIEnsureResult: Codable {
    let input: String
    let output: String
    let action: String
}

private struct CLIBatchEnsureResult: Codable {
    let total: Int
    let created: Int
    let updated: Int
    let unchanged: Int
    let rules: [CLIEnsureResult]
}
