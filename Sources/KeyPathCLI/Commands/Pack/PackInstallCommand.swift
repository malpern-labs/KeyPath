import ArgumentParser
import Foundation
import KeyPathAppKit
import KeyPathCLISupport
import KeyPathRulesCore

struct PackInstall: AsyncParsableCommand, PreviewsChanges, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install a pack"
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var resolution: PackResolutionOptions

    @Flag(help: "Keep customized settings when the pack would ask about replacing them")
    var keepSettings = false

    @Argument(help: "Pack name, slug, or ID (e.g., 'vim-navigation', 'Home Row Mods')")
    var nameOrId: String

    @Option(name: .customLong("setting"), help: "Quick setting value (key=value, repeatable)")
    var settings: [String] = []

    @Flag(help: "Regenerate config and reload Kanata after installing")
    var apply: Bool = false

    mutating func run() async throws {
        let command = self
        try await CLIConfigurationOperation.run { operation in
            try await command.run(operation: operation)
        }
    }

    @MainActor
    private func run(operation: CLIConfigurationOperation) async throws {
        let ctx = globals.outputContext

        let changes = try packOptionChanges(settings, context: ctx)
        var resolving = try resolution.resolution(globals.onConflict, context: ctx)
        if keepSettings { resolving.insert(.keepSettings) }

        let facade = operation.packs
        let spinner = CLISpinner(context: ctx)
        defer { spinner.stop() }

        do {
            if !globals.dryRun {
                spinner.start("Installing '\(nameOrId)'...")
            }

            let result = try await facade.installPack(
                nameOrId: nameOrId,
                options: changes,
                resolving: resolving,
                dryRun: globals.dryRun
            )

            let alreadyOn = result.action == "already-installed"
            if alreadyOn, !changes.isEmpty {
                // Running a setup script again still leaves the pack as the script says.
                _ = try await facade.configurePack(nameOrId: nameOrId, options: changes, resolving: resolving, dryRun: globals.dryRun)
            }

            switch result.action {
            case "already-installed":
                spinner.stop()
            case "would-install":
                break
            default:
                spinner.succeed("Installed '\(result.packName)'")
            }

            CLIOutput.write(result, context: ctx) {
                switch result.action {
                case "already-installed":
                    let options = settings.isEmpty ? "" : "\n  \(globals.dryRun ? "Would set" : "Set") \(settings.joined(separator: ", "))"
                    return "Pack '\(result.packName)' is already installed.\(options)" + result.warnings.map { "\n  \($0)" }.joined()
                case "would-install":
                    var lines = ["Would install '\(result.packName)'"]
                    if !settings.isEmpty {
                        lines.append("  Settings: \(settings.joined(separator: ", "))")
                    }
                    for warning in result.warnings {
                        lines.append("  \(warning)")
                    }
                    return lines.joined(separator: "\n")
                default:
                    var lines: [String] = []
                    if !settings.isEmpty {
                        lines.append("  Settings: \(settings.joined(separator: ", "))")
                    }
                    for warning in result.warnings {
                        lines.append("  \(warning)")
                    }
                    return lines.isEmpty ? "" : lines.joined(separator: "\n")
                }
            }

            if result.action == "installed" || (alreadyOn && !changes.isEmpty && !globals.dryRun) {
                try await applyConfigurationOrHint(apply: apply, context: ctx, facade: operation.config)
            }
        } catch let exit as ExitCode {
            // Already explained. The pack itself may have been saved.
            throw exit
        } catch is CLIPackNotFound {
            spinner.fail("Pack not found: '\(nameOrId)'")
            throw await packNotFound(nameOrId, facade: facade, context: ctx)
        } catch {
            spinner.fail("'\(nameOrId)' was not changed")
            throw packFailure(error, context: ctx)
        }
    }
}
