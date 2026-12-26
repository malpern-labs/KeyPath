import ArgumentParser
import KeyPathAppKit
import KeyPathCLISupport

struct PackOptionsList: AsyncParsableCommand, Sendable {
    static let configuration = CommandConfiguration(
        commandName: "options",
        abstract: "List a pack's options, what they are now and what they can be"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "Pack or collection name, slug, or ID (e.g., 'home-row-mods')")
    var nameOrId: String

    mutating func run() async throws {
        let command = self
        let context = globals.outputContext
        try await CLIConfigurationOperation.run { operation in
            do {
                let result = try await operation.packs.options(nameOrId: command.nameOrId)
                CLIOutput.write(result, context: context) {
                    result.options.isEmpty ? "\(result.packName) has no options."
                        : "\(result.packName)\(result.isInstalled ? "" : " (off)")\n\(packOptionLines(result.options))"
                }
            } catch is CLIPackNotFound {
                throw await packNotFound(command.nameOrId, facade: operation.packs, context: context)
            } catch {
                throw packFailure(error, context: context)
            }
        }
    }
}
