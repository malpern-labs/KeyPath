import ArgumentParser
import Foundation
import KeyPathCLISupport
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

    @Option(name: .customLong("tap-timeout"), help: "Tap-repress window in ms for ordinary tap-hold, hold threshold for opposite-hand mode (default: 200)")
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

    func run(operation: CLIConfigurationOperation, config: ConfigFacade? = nil) async throws {
        let config = config ?? operation.config
        let ctx = globals.outputContext
        let facade = operation.rules

        if let fromFile {
            try await runBatch(file: fromFile, facade: facade, ctx: ctx, config: config)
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
            let result = try await ensure([spec], facade: facade, config: config)[0]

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

            if shouldApplyOrHint(changed: result.action != "unchanged") {
                try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config)
            }
        }
    }

    private func runBatch(file: String, facade: RulesFacade, ctx: OutputContext, config: ConfigFacade) async throws {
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

        let results = try await ensure(specs, facade: facade, config: config)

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
            try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config)
        }
    }

    /// An earlier --apply may have saved successfully and then failed to reload.
    /// Honor an explicit retry even when there is no new file edit.
    func shouldApplyOrHint(changed: Bool) -> Bool {
        !globals.dryRun && (changed || apply)
    }

    private func ensure(_ specs: [EnsureSpec], facade: RulesFacade, config: ConfigFacade) async throws -> [CLIEnsureResult] {
        do {
            let dryRun = globals.dryRun
            let changes = try await facade.ensureRemaps(specs, dryRun: dryRun) { rules in
                try await config.validateCandidate(rules, dryRun: dryRun)
            }
            return zip(specs, changes).map { spec, change in
                let action = switch change {
                case .unchanged: "unchanged"
                case .created: globals.dryRun ? "would-create" : "created"
                case .updated: globals.dryRun ? "would-update" : "updated"
                }
                return CLIEnsureResult(input: spec.input, output: spec.output, action: action)
            }
        } catch let invalid as EnsureValidationError {
            let error = CLIError.validation(invalid.localizedDescription, hint: "Nothing was written.")
            CLIOutput.writeError(error, context: globals.outputContext)
            throw error.code.exitCode
        } catch let collision as CLICollectionConflictError {
            let error = CLIError.conflict(
                collision.description,
                hint: "Turn off the conflicting mapping or choose a different key. Nothing was written.",
                details: [collision.explanation]
            )
            CLIOutput.writeError(error, context: globals.outputContext)
            throw CLIExitCode.conflict.exitCode
        }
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
