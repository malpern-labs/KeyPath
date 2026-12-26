import ArgumentParser
import KeyPathAppKit
import KeyPathCLISupport

struct PackConfigure: AsyncParsableCommand, PreviewsChanges, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "configure",
        abstract: "Change a pack's options",
        discussion: """
        'keypath-cli pack options <pack>' lists them. A list of keys is comma-separated, one key's \
        choice is name.key=value, and longer values can come from a file with name=@file.json.

          keypath-cli pack configure caps-lock-to-escape --setting tap=esc --setting hold=hyper
          keypath-cli pack configure home-row-mods --setting modifierAssignments.a=lctl
        """
    )

    @OptionGroup var globals: GlobalOptions
    @OptionGroup var resolution: PackResolutionOptions

    @Argument(help: "Pack or collection name, slug, or ID (e.g., 'home-row-mods')")
    var nameOrId: String

    @Option(name: .customLong("setting"), help: "An option and its new value (name=value, repeatable)")
    var settings: [String] = []

    @Flag(help: "Regenerate config and reload Kanata after configuring")
    var apply: Bool = false

    mutating func run() async throws {
        let command = self
        try await CLIConfigurationOperation.run { operation in
            try await command.run(operation: operation)
        }
    }

    private func run(operation: CLIConfigurationOperation) async throws {
        let context = globals.outputContext
        guard !settings.isEmpty else {
            let error = CLIError.validation("No settings provided", hint: "Use --setting name=value. 'keypath-cli pack options \(nameOrId)' lists them.")
            CLIOutput.writeError(error, context: context)
            throw error.code.exitCode
        }
        let changes = try packOptionChanges(settings, context: context)
        do {
            let result = try await operation.packs.configurePack(
                nameOrId: nameOrId, options: changes,
                resolving: resolution.resolution(globals.onConflict, context: context), dryRun: globals.dryRun
            )
            CLIOutput.write(result, context: context) {
                "\(globals.dryRun ? "Would configure" : "Configured") \(result.packName): \(settings.joined(separator: ", "))"
            }
        } catch is CLIPackNotFound {
            throw await packNotFound(nameOrId, facade: operation.packs, context: context)
        } catch {
            throw packFailure(error, context: context)
        }
        if !globals.dryRun {
            try await applyConfigurationOrHint(apply: apply, context: context, facade: operation.config)
        }
    }
}
