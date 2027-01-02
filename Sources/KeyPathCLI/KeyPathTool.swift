import ArgumentParser
import Foundation
import KeyPathCLICommon
@_exported import KeyPathCLIHelp
import KeyPathCLISupport
import KeyPathRulesCore

public struct KeyPathCLI: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "keypath-cli",
        abstract: "KeyPath keyboard remapping — configure, query, control, simulate",
        discussion: "keypath-cli status|start|stop|restart, doctor, setup and uninstall ask the running KeyPath.app (launching it when needed). macOS permission switches still need a person; setup opens the right pane and waits.",
        version: CLIVersion.current,
        subcommands: [
            // Plumbing (noun-verb)
            Rule.self,
            Collection.self,
            Layer.self,
            Pack.self,
            Service.self,
            Config.self,
            Settings.self,
            System.self,
            Export.self,
            Import.self,
            Simulate.self,
            Doctor.self,
            Setup.self,
            Uninstall.self,
            Help.self,
            Completions.self,
            // Porcelain shortcuts (hidden from --help)
            StatusShortcut.self,
            StartShortcut.self,
            StopShortcut.self,
            RestartShortcut.self,
            RemapShortcut.self,
            LogsShortcut.self,
            UnmapShortcut.self,
        ]
    )

    public static func main() async {
        var parsed: (any ParsableCommand)?
        do {
            var command = try parseAsRoot()
            parsed = command
            try refusePreviewIfUnsupported(command)
            if var command = command as? any AsyncParsableCommand {
                try await command.run()
            } else {
                try command.run()
            }
        } catch {
            exit(withError: reported(error, from: parsed))
        }
    }

    /// Any command that saves rules can have its save refused. Report that once here,
    /// so no command can forget, and a script can tell why from the code.
    static func reported(_ error: any Error, from command: (any ParsableCommand)?) -> any Error {
        guard let refusal = refusal(from: error) else { return error }
        guard let globals = command.flatMap(globalOptions) else {
            FileHandle.standardError.write(Data("Error: \(refusal.message)\n".utf8))
            return refusal.code.exitCode
        }
        CLIOutput.writeError(refusal, context: globals.outputContext)
        return refusal.code.exitCode
    }

    /// The errors that a save can end with, before anything is written.
    static func refusal(from error: any Error) -> CLIError? {
        switch error {
        case let changed as RulesChangedDuringEditError:
            .conflict(changed.description)
        case let refused as RefusedChangeError:
            switch refused.problem {
            case let .unknownKey(key, label):
                .invalidKey(key, label: label, details: ["Refused: \(refused.names.joined(separator: ", ")). Nothing was saved."])
            case .refused:
                CLIError(code: .kanataInvalid, message: refused.description, hint: "Change it, then try again.",
                         details: nil, docsUrl: nil)
            case .notChecked:
                CLIError(code: .serviceUnreachable, message: refused.description,
                         hint: "Reinstall KeyPath, then try again. Until then, 'rule disable' and 'rule remove' still work.",
                         details: nil, docsUrl: nil)
            }
        case let conflict as CLICollectionConflictError:
            .conflict(
                conflict.description + ". Nothing was saved.",
                hint: "Choose another key or change the existing binding first.", details: [conflict.explanation]
            )
        case let layer as LayerEdit.Refusal:
            .validation(layer.message, hint: "Nothing was saved.")
        default:
            nil
        }
    }

    static func globalOptions(of command: any ParsableCommand) -> GlobalOptions? {
        // A shortcut holds the whole command it stands for, one level down.
        switch command {
        case let shortcut as RemapShortcut: shortcut.rule.globals
        case let shortcut as UnmapShortcut: shortcut.rule.globals
        case let shortcut as LogsShortcut: shortcut.logs.globals
        default: Mirror(reflecting: command).children.lazy.compactMap { ($0.value as? OptionGroup<GlobalOptions>)?.wrappedValue }.first
        }
    }

    /// Every command takes `--dry-run`. One that can't preview says so rather than making the change.
    private static func refusePreviewIfUnsupported(_ command: any ParsableCommand) throws {
        guard !(command is any PreviewsChanges),
              let globals = globalOptions(of: command),
              globals.dryRun
        else { return }
        let error = CLIError.validation("This command can't preview its changes.", hint: "Nothing was changed. Run it without --dry-run.")
        CLIOutput.writeError(error, context: globals.outputContext)
        throw error.code.exitCode
    }
}

/// A command that honors `--dry-run`.
protocol PreviewsChanges {}
