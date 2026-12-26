import ArgumentParser
import Foundation
import KeyPathCLICommon
import KeyPathCLISupport
import KeyPathCore

struct Settings: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "settings",
        abstract: "List and change KeyPath's settings",
        discussion: "KeyPath.app must be running: it makes the change, so you see it at once.",
        subcommands: [SettingsList.self, SettingsGet.self, SettingsSet.self]
    )
}

struct SettingsList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List every setting, what it is now and what it can be")

    @OptionGroup var globals: GlobalOptions

    mutating func run() async throws {
        let context = globals.outputContext
        let settings = try askForSettings(.settings, globals: globals).settings ?? []
        CLIOutput.write(settings, context: context) { settings.map(settingLine).joined(separator: "\n") }
    }
}

struct SettingsGet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "Show one setting")

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "The setting's name, from 'settings list'")
    var name: String

    mutating func run() async throws {
        let context = globals.outputContext
        let settings = try askForSettings(.settings, globals: globals).settings ?? []
        guard let setting = settings.first(where: { $0.name == name.lowercased() }) else {
            let error = CLIError.notFound("Setting", query: name, listCommand: "keypath-cli settings list")
            CLIOutput.writeError(error, context: context)
            throw error.code.exitCode
        }
        CLIOutput.write(setting, context: context) { setting.value }
    }
}

struct SettingsSet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Change settings",
        discussion: "Example: keypath-cli settings set overlay-opacity=80 key-labels=words"
    )

    @OptionGroup var globals: GlobalOptions

    @Argument(help: "One or more name=value")
    var changes: [String]

    mutating func run() async throws {
        let context = globals.outputContext
        let changes = try packOptionChanges(changes, context: context)
        var done: [RuntimeControl.Setting] = []
        for change in changes {
            let response = try askForSettings(.changeSetting, argument: "\(change.name)=\(change.value)", globals: globals)
            guard response.ok, let setting = response.settings?.first else {
                let before = done.isEmpty ? "Nothing was changed." : "Already changed: \(done.map(\.name).joined(separator: ", "))."
                let error = CLIError.validation(response.lastError ?? "KeyPath didn't change \(change.name).", hint: before)
                CLIOutput.writeError(error, context: context)
                throw error.code.exitCode
            }
            done.append(setting)
        }
        CLIOutput.write(done, context: context) { done.map { "\($0.name) = \($0.value)" }.joined(separator: "\n") }
    }
}

private func askForSettings(_ operation: RuntimeControl.Operation, argument: String? = nil,
                            globals: GlobalOptions) throws -> RuntimeControl.Response
{
    do {
        return try RuntimeControlClient.send(operation, timeout: globals.timeout, argument: argument)
    } catch {
        let failure = RuntimeControlClient.appUnreachable(error, action: "settings")
        CLIOutput.writeError(failure, context: globals.outputContext)
        throw failure.code.exitCode
    }
}

private func settingLine(_ setting: RuntimeControl.Setting) -> String {
    let choices = setting.choices.isEmpty ? "" : "\n    \(setting.choices.joined(separator: ", "))"
    return "\(setting.name) = \(setting.value)\n    \(setting.summary)\(choices)"
}
