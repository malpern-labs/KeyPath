import ArgumentParser
import Foundation
import KeyPathCLISupport
import KeyPathCore
import KeyPathRulesCore

struct RuleAdd: AsyncParsableCommand, PreviewsChanges, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Create or modify a key remapping"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Input key to remap (e.g., caps, lalt)")
    var input: String

    @Argument(help: "Output key for simple remap (e.g., esc, lctl)")
    var output: String?

    @Option(help: "Full KeyAction as JSON (e.g., '{\"hyper\":{}}')")
    var action: String?

    @Option(help: "Full MappingBehavior as JSON")
    var behavior: String?

    @Option(help: "Key to emit on tap (for tap-hold)")
    var tap: String?

    @Option(help: "Key to emit on hold (for tap-hold)")
    var hold: String?

    @Option(name: .customLong("tap-timeout"), help: "Tap-hold timeout in milliseconds (default: 200)")
    var tapTimeout: Int = 200

    @Option(help: "Alternate output when shift is held")
    var shifted: String?

    @Option(help: "Target layer for this rule (default: base)")
    var layer: String?

    @Option(help: "Human-readable title for the rule")
    var title: String?

    @Option(help: "Optional notes/description")
    var notes: String?

    @Flag(help: "Regenerate config and reload Kanata after saving")
    var apply: Bool = false

    func validate() throws {
        if (tap != nil) != (hold != nil) {
            throw ValidationError("--tap and --hold must be used together")
        }
        if shifted != nil, tap != nil || behavior != nil {
            throw ValidationError("--shifted cannot be combined with --tap/--hold or --behavior")
        }
        let modeCount = [output != nil, action != nil, tap != nil].filter { $0 }.count
        if modeCount > 1 {
            throw ValidationError("Specify only one of: <output>, --action, or --tap/--hold")
        }
        if modeCount == 0, behavior == nil {
            throw ValidationError("Specify an output key, --action, --tap/--hold, or --behavior")
        }
    }

    mutating func run() async throws {
        let command = self
        try await CLIConfigurationOperation.run { operation in
            try await command.run(facade: operation.rules) {
                try await applyConfigurationOrHint(apply: command.apply, context: command.globals.outputContext, facade: operation.config)
            }
        }
    }

    func run(facade: RulesFacade, applyOrHint: @Sendable () async throws -> Void) async throws {
        let ctx = globals.outputContext
        let validator = SimulatorFacade()

        guard validator.validateKey(input) != nil else {
            let error = CLIError.invalidKey(input, label: "input")
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        }

        let resolvedAction: KeyAction
        var resolvedBehavior: MappingBehavior?

        if let actionJSON = action {
            resolvedAction = try decodeAction(actionJSON, context: ctx)
            guard !resolvedAction.isEmpty else {
                let error = CLIError.validation("The --action key cannot be empty.")
                CLIOutput.writeError(error, context: ctx)
                throw error.code.exitCode
            }
        } else if let tap, let hold {
            for (key, label) in [(tap, "tap"), (hold, "hold")] {
                guard validator.validateKey(key) != nil else {
                    let error = CLIError.invalidKey(key, label: label)
                    CLIOutput.writeError(error, context: ctx)
                    throw error.code.exitCode
                }
            }
            // The behavior initializer clamps non-positive values. Reject the raw CLI argument first.
            do {
                try EnsureSpec.validateTimeout(tapTimeout)
            } catch {
                let error = CLIError.validation("Invalid tap timeout.")
                CLIOutput.writeError(error, context: ctx)
                throw error.code.exitCode
            }
            resolvedAction = .keystroke(key: tap)
            resolvedBehavior = .dualRole(DualRoleBehavior(
                tapAction: .keystroke(key: tap),
                holdAction: .keystroke(key: hold),
                tapTimeout: tapTimeout
            ))
        } else if let output {
            guard validator.validateKey(output) != nil else {
                let error = CLIError.invalidKey(output, label: "output")
                CLIOutput.writeError(error, context: ctx)
                throw error.code.exitCode
            }
            resolvedAction = .keystroke(key: output)
        } else {
            // Only a behavior-only request has no explicit action.
            resolvedAction = .keystroke(key: input)
        }

        if let behaviorJSON = behavior {
            resolvedBehavior = try decodeBehavior(behaviorJSON, context: ctx)
        }

        let conflictStrategy: CLIConflictStrategy = switch globals.onConflict {
        case .fail: .fail
        case .replace: .replace
        case .skip: .skip
        case .merge: .merge
        }

        do {
            let result = try await facade.addRule(
                input: input,
                action: resolvedAction,
                behavior: resolvedBehavior,
                shiftedOutput: shifted,
                title: title,
                notes: notes,
                targetLayer: layer,
                onConflict: conflictStrategy,
                dryRun: globals.dryRun
            )

            if globals.dryRun {
                let preview: DryRunOutput = switch result {
                case let .created(detail): .init(wouldCreate: true, status: "would-create", rule: detail)
                case let .replaced(detail): .init(wouldCreate: false, status: "would-replace", rule: detail)
                case let .merged(detail): .init(wouldCreate: false, status: "would-merge", rule: detail)
                case .skipped: .init(wouldCreate: false, status: "would-skip", rule: nil)
                }
                CLIOutput.write(preview, context: ctx) {
                    switch result {
                    case let .created(detail): "Would create rule: \(input) → \(detail.action.displayName)"
                    case let .replaced(detail): "Would replace rule: \(input) → \(detail.action.displayName)"
                    case let .merged(detail): "Would merge rule: \(input) → \(detail.action.displayName)"
                    case .skipped: "Would skip rule: \(input)"
                    }
                }
                return
            }

            CLIOutput.write(result, context: ctx) {
                switch result {
                case let .created(detail):
                    "Created rule: \(detail.input) → \(detail.action.displayName)"
                case let .replaced(detail):
                    "Replaced rule: \(detail.input) → \(detail.action.displayName)"
                case let .merged(detail):
                    "Merged rule: \(detail.input) → \(detail.action.displayName)"
                case .skipped:
                    "Skipped: rule already exists for '\(input)'"
                }
            }
        } catch let KeyPathError.configuration(.validationFailed(errors)) {
            let error = CLIError.validation(errors.joined(separator: " "))
            CLIOutput.writeError(error, context: ctx)
            throw error.code.exitCode
        } catch let mergeErr as CLIMergeError {
            let error = CLIError.conflict(
                mergeErr.description,
                hint: "Use --on-conflict=replace to overwrite instead"
            )
            CLIOutput.writeError(error, context: ctx)
            throw CLIExitCode.conflict.exitCode
        } catch let collisionErr as CLICollectionConflictError {
            let error = CLIError.conflict(
                collisionErr.description,
                hint: "Disable the collection that owns this key (keypath-cli collection disable <name>), or pick a different key. Nothing was written.",
                details: [collisionErr.explanation]
            )
            CLIOutput.writeError(error, context: ctx)
            throw CLIExitCode.conflict.exitCode
        } catch let conflict as CLIConflictError {
            let error = CLIError.conflict(
                conflict.description,
                hint: conflict.ambiguous
                    ? "Use a canonical key name and check the existing layer and rules. Nothing was written."
                    : "Use --on-conflict=replace to overwrite, --on-conflict=skip to no-op, or --on-conflict=merge to combine"
            )
            CLIOutput.writeError(error, context: ctx)
            throw CLIExitCode.conflict.exitCode
        }

        try await applyOrHint()
    }

    private func decodeAction(_ json: String, context: OutputContext) throws -> KeyAction {
        guard let data = json.data(using: .utf8) else {
            let error = CLIError.validation("Invalid JSON for --action")
            CLIOutput.writeError(error, context: context)
            throw error.code.exitCode
        }
        do {
            return try JSONDecoder().decode(KeyAction.self, from: data)
        } catch {
            let cliError = CLIError.validation(
                "Failed to decode --action JSON",
                hint: "Run 'keypath-cli help-topics schemas action' for valid formats",
                details: [error.localizedDescription]
            )
            CLIOutput.writeError(cliError, context: context)
            throw cliError.code.exitCode
        }
    }

    private func decodeBehavior(_ json: String, context: OutputContext) throws -> MappingBehavior {
        guard let data = json.data(using: .utf8) else {
            let error = CLIError.validation("Invalid JSON for --behavior")
            CLIOutput.writeError(error, context: context)
            throw error.code.exitCode
        }
        do {
            return try JSONDecoder().decode(MappingBehavior.self, from: data)
        } catch {
            let cliError = CLIError.validation(
                "Failed to decode --behavior JSON",
                hint: "Run 'keypath-cli help-topics schemas behavior' for valid formats",
                details: [error.localizedDescription]
            )
            CLIOutput.writeError(cliError, context: context)
            throw cliError.code.exitCode
        }
    }
}

private struct DryRunOutput: Codable {
    let wouldCreate: Bool
    let status: String
    let rule: CLIRuleDetail?
}
