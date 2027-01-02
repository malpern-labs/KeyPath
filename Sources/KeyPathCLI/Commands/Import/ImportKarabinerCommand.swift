import ArgumentParser
import Foundation
import KeyPathCLISupport
import KeyPathRulesCore

struct ImportKarabiner: AsyncParsableCommand, PreviewsChanges, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "karabiner",
        abstract: "Import rules from a Karabiner-Elements configuration"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Path to karabiner.json or complex_modifications rule file")
    var path: String

    @Option(name: .customLong("collection"), help: "Merge all rules into a single collection with this name")
    var collectionName: String?

    @Option(name: .customLong("profile"), help: "Profile index to import (default: selected profile)")
    var profileIndex: Int?

    @Flag(name: .long, help: "Regenerate config and reload Kanata after importing")
    var apply: Bool = false

    mutating func run() async throws {
        let ctx = globals.outputContext

        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let cliError = CLIError.validation(
                "Cannot read file: \(url.path)",
                hint: "Check that the file exists and is readable"
            )
            CLIOutput.writeError(cliError, context: ctx)
            throw cliError.code.exitCode
        }

        let importResult: CLIKarabinerImportResult
        do {
            importResult = try CollectionsFacade().importFromKarabiner(
                data: data,
                collectionName: collectionName,
                profileIndex: profileIndex
            )
        } catch {
            let cliError = CLIError.validation(
                "Failed to parse Karabiner configuration: \(error.localizedDescription)",
                hint: "Ensure the file is a valid Karabiner-Elements JSON configuration"
            )
            CLIOutput.writeError(cliError, context: ctx)
            throw cliError.code.exitCode
        }

        let command = self
        try await CLIConfigurationOperation.edit(dryRun: globals.dryRun) { try await command.save(importResult, operation: $0) }
    }

    func save(_ converted: CLIKarabinerImportResult, operation: CLIConfigurationOperation) async throws {
        let ctx = globals.outputContext
        let facade = operation.collections
        var importResult = converted
        let conflictStrategy: CLIConflictStrategy = switch globals.onConflict {
        case .fail: .fail
        case .replace, .merge: .replace
        case .skip: .skip
        }

        // Find a name conflict before anything is written.
        if conflictStrategy == .fail {
            let existing = await Set(facade.loadRuleCollections().map(\.name))
            var seen = existing
            if let conflict = importResult.collections.first(where: { !seen.insert($0.name).inserted }) {
                let cliError = CLIError.conflict(
                    "Collection '\(conflict.name)' already exists",
                    hint: "Use --on-conflict=replace to overwrite, or --on-conflict=skip to no-op"
                )
                CLIOutput.writeError(cliError, context: ctx)
                throw CLIExitCode.conflict.exitCode
            }
        }

        // App rules are saved first, so check the collections together with them before anything is written.
        let preview: CollectionsFacade
        do {
            preview = try await facade.withImportedAppRules(apply ? importResult.appKeymaps : [])
        } catch { throw appRulesRefused(error, context: ctx) }
        _ = try await preview.importCollections(importResult.collections, onConflict: conflictStrategy, dryRun: true)
        if globals.dryRun {
            CLIOutput.write(importResult, context: ctx) {
                formatDryRunOutput(importResult)
            }
            return
        }

        // App rules are saved and applied together, so they need --apply. They go
        // first: their write checks the config on disk against the saved rules,
        // which the collections below change before the config is regenerated.
        if !importResult.appKeymaps.isEmpty, apply {
            do {
                try await operation.config.importKarabinerAppKeymaps(importResult.appKeymaps)
            } catch { throw appRulesRefused(error, context: ctx) }
            importResult.appRulesImported = true
        }

        let importedCollections: [CLIRuleCollection]
        do {
            importedCollections = try await facade.importCollections(importResult.collections, onConflict: conflictStrategy)
        } catch let conflict as AmbiguousCollectionMatch {
            let cliError = CLIError.conflict(
                "Collection '\(conflict.query)' already exists",
                hint: "Use --on-conflict=replace to overwrite, or --on-conflict=skip to no-op"
            )
            CLIOutput.writeError(cliError, context: ctx)
            noteSavedAppRules(importResult, context: ctx)
            throw CLIExitCode.conflict.exitCode
        } catch is RulesChangedDuringEditError where importResult.appRulesImported {
            // The usual message says that nothing was saved, but the app rules were.
            let cliError = CLIError.conflict(
                "Your collections changed while this command was running. The \(importResult.appRules.count) app rule(s) were saved, but no collections were.",
                hint: "Run the import again."
            )
            CLIOutput.writeError(cliError, context: ctx)
            throw cliError.code.exitCode
        } catch {
            noteSavedAppRules(importResult, context: ctx)
            throw error
        }

        CLIOutput.write(importResult, context: ctx) {
            formatImportOutput(importResult, importedCollections: importedCollections)
        }
        if !importResult.appRules.isEmpty, !apply {
            CLIOutput.progress(
                "\(importResult.appRules.count) app rule(s) were not imported. App rules are saved and applied together: run the import again with --apply.",
                context: ctx
            )
        }

        // Imported rules are saved but not active until the config is regenerated.
        if !importedCollections.isEmpty || (apply && !importResult.appRules.isEmpty) {
            try await applyConfigurationOrHint(apply: apply, context: ctx, facade: operation.config)
        }
    }

    private func appRulesRefused(_ error: any Error, context: OutputContext) -> ExitCode {
        let cliError = CLIError.validation(
            "App rules were not imported: \(error.localizedDescription)",
            hint: "No rules were imported. A shortcut that already does something else in that app must be changed in KeyPath or in the file. If you have unapplied changes, run 'keypath-cli config apply', then import again."
        )
        CLIOutput.writeError(cliError, context: context)
        return cliError.code.exitCode
    }

    private func formatDryRunOutput(_ result: CLIKarabinerImportResult) -> String {
        let totalMappings = result.collections.map(\.mappings.count).reduce(0, +)
        var lines: [String] = []
        lines.append("Karabiner import preview (profile: \(result.profileName)):")
        lines.append("  \(result.collections.count) collection(s), \(totalMappings) mapping(s)")
        for col in result.collections {
            lines.append("  - \(col.name) (\(col.mappings.count) mappings)")
        }
        appendAppRules(result, heading: "\(result.appRules.count) app rule(s):", to: &lines)
        appendSkippedAndWarnings(result, to: &lines)
        return lines.joined(separator: "\n")
    }

    private func formatImportOutput(_ result: CLIKarabinerImportResult, importedCollections: [CLIRuleCollection]) -> String {
        var lines: [String] = []
        lines.append("Imported \(importedCollections.count) collection(s) from Karabiner profile '\(result.profileName)':")
        for col in importedCollections {
            lines.append("  + \(col.name) (\(col.mappingCount) mappings)")
        }
        appendAppRules(
            result,
            heading: apply
                ? "\(result.appRules.count) app rule(s) saved (a shortcut already there with the same action is left as it is):"
                : "\(result.appRules.count) app rule(s) found, not imported without --apply:",
            to: &lines
        )
        appendSkippedAndWarnings(result, to: &lines)
        return lines.joined(separator: "\n")
    }

    /// The app rules were written before the step that failed.
    private func noteSavedAppRules(_ result: CLIKarabinerImportResult, context: OutputContext) {
        guard result.appRulesImported else { return }
        CLIOutput.progress(
            "\(result.appRules.count) app rule(s) were already saved. Run 'keypath-cli config apply' to load them.",
            context: context
        )
    }

    private func appendAppRules(_ result: CLIKarabinerImportResult, heading: String, to lines: inout [String]) {
        guard !result.appRules.isEmpty else { return }
        lines.append(heading)
        for rule in result.appRules {
            lines.append("  - \(rule.app): \(rule.input) → \(rule.output)")
        }
    }

    private func appendSkippedAndWarnings(_ result: CLIKarabinerImportResult, to lines: inout [String]) {
        if !result.skippedRules.isEmpty {
            lines.append("\(result.skippedRules.count) rule(s) skipped:")
            for skipped in result.skippedRules {
                lines.append("  - \(skipped.description): \(skipped.reason)")
            }
        }
        if !result.warnings.isEmpty {
            for warning in result.warnings {
                lines.append("Warning: \(warning)")
            }
        }
    }
}
