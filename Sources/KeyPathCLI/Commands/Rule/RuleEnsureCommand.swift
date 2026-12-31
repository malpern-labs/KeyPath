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

    @Option(name: .customLong("tap-timeout"), help: "Tap-hold timeout in ms (default: 200)")
    var tapTimeout: Int = 200

    @Option(name: .customLong("from-file"), help: "JSON file with array of rules to ensure (batch mode)")
    var fromFile: String?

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
            try await config.recoverInterruptedWrite(dryRun: globals.dryRun)
            let found = try await checkConflicts([spec], facade: facade)
            let result = try await ensureOne(spec: spec, existing: found[0], facade: facade, dryRun: globals.dryRun)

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

            if result.action == "created" || result.action == "updated" {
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

        try await config.recoverInterruptedWrite(dryRun: globals.dryRun)
        let found = try await checkConflicts(specs, facade: facade)
        var results: [CLIEnsureResult] = []
        for (spec, existing) in zip(specs, found) {
            let result = try await ensureOne(spec: spec, existing: existing, facade: facade, dryRun: globals.dryRun)
            results.append(result)
        }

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
        if hadChanges {
            try await applyConfigurationOrHint(apply: apply, context: ctx, facade: config)
        }
    }

    /// The command holds the directory permit through the last write. Check the
    /// entire batch first so a later conflict cannot leave a prefix saved.
    private func checkConflicts(_ specs: [EnsureSpec], facade: RulesFacade) async throws -> [CLIRuleDetail?] {
        try await reportingRuleConflicts(context: globals.outputContext) {
            try await facade.requireGeneratable(inOrder: specs.map(\.rule))
        }
    }

    /// `existing` is the rule this row finds on its key, after any earlier rows.
    private func ensureOne(
        spec: EnsureSpec, existing: CLIRuleDetail?, facade: RulesFacade, dryRun: Bool
    ) async throws -> CLIEnsureResult {
        let isSaved = existing.map { RulesFacade.isAlreadySaved(spec.rule, as: $0) } ?? false
        if isSaved, existing?.isEnabled == true {
            return CLIEnsureResult(input: spec.input, output: spec.output, action: "unchanged")
        }

        if dryRun {
            let action = existing != nil ? "would-update" : "would-create"
            return CLIEnsureResult(input: spec.input, output: spec.output, action: action)
        }

        if isSaved {
            // Turning it on keeps its notes, device overrides and pack.
            _ = try await facade.enableRule(input: spec.input)
        } else if let hold = spec.hold {
            _ = try await facade.addTapHoldRemap(input: spec.input, tap: spec.output, hold: hold, timeout: spec.timeout)
        } else {
            _ = try await facade.addSimpleRemap(input: spec.input, output: spec.output)
        }

        let action = existing != nil ? "updated" : "created"
        return CLIEnsureResult(input: spec.input, output: spec.output, action: action)
    }
}

/// Report a rule that generation would refuse, and exit with the conflict code.
func reportingRuleConflicts<Value>(context: OutputContext, _ body: () async throws -> Value) async throws -> Value {
    do {
        return try await body()
    } catch let error where error is CLICollectionConflictError || error is CLIUnusableRuleError {
        let reason = "\(error)"
        let conflict = CLIError.conflict(
            reason + (reason.hasSuffix(".") ? "" : ".") + " The rule was not saved.",
            hint: "Choose another key or change the existing binding first."
        )
        CLIOutput.writeError(conflict, context: context)
        throw conflict.code.exitCode
    }
}

struct EnsureSpec: Codable {
    let input: String
    let output: String
    let hold: String?
    let timeout: Int

    init(input: String, output: String, hold: String? = nil, timeout: Int = 200) {
        self.input = input
        self.output = output
        self.hold = hold
        self.timeout = timeout
    }

    var rule: CustomRule {
        RulesFacade.remapRule(input: input, output: output, hold: hold, timeout: timeout)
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
