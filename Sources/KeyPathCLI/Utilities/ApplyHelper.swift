import ArgumentParser
import Foundation
import KeyPathCLISupport

func applyConfigurationOrHint(apply: Bool, context: OutputContext, facade: ConfigFacade) async throws {
    if apply {
        let result = try await facade.applyConfiguration()
        if result.reloadSuccess {
            if let message = appliedMessage(context: context) { CLIOutput.writeRaw(message) }
        } else {
            let error = CLIError.serviceUnreachable(hint: "Config written but Kanata reload failed. Run 'keypath-cli service reload' once Kanata is running.")
            CLIOutput.writeError(error, context: context)
            throw error.code.exitCode
        }
    } else {
        CLIOutput.progress("Run 'keypath-cli config apply' to regenerate config and reload Kanata.", context: context)
    }
}

/// The command has already printed its own answer. A second JSON document after
/// it would make the output unreadable to a script, so with JSON the exit code
/// alone says that the change was applied.
func appliedMessage(context: OutputContext) -> String? {
    context.shouldOutputJSON ? nil : "Config applied and Kanata reloaded."
}
