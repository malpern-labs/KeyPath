import ArgumentParser
import Foundation
import KeyPathCLICommon
@_exported import KeyPathCLIHelp
import KeyPathCLISupport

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
        do {
            var command = try parseAsRoot()
            try refusePreviewIfUnsupported(command)
            if var command = command as? any AsyncParsableCommand {
                try await command.run()
            } else {
                try command.run()
            }
        } catch {
            exit(withError: error)
        }
    }

    /// Every command takes `--dry-run`. One that can't preview says so rather than making the change.
    private static func refusePreviewIfUnsupported(_ command: any ParsableCommand) throws {
        guard !(command is any PreviewsChanges),
              let globals = Mirror(reflecting: command).children.lazy.compactMap({ ($0.value as? OptionGroup<GlobalOptions>)?.wrappedValue }).first,
              globals.dryRun
        else { return }
        let error = CLIError.validation("This command can't preview its changes.", hint: "Nothing was changed. Run it without --dry-run.")
        CLIOutput.writeError(error, context: globals.outputContext)
        throw error.code.exitCode
    }
}

/// A command that honors `--dry-run`.
protocol PreviewsChanges {}
