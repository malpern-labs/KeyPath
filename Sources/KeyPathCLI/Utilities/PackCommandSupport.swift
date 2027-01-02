import ArgumentParser
import Foundation
import KeyPathAppKit
import KeyPathCLISupport
import KeyPathRulesCore

/// What a command that changes packs may decide without asking.
struct PackResolutionOptions: ParsableArguments, Sendable {
    @Flag(name: .customLong("enable-required"), help: "Also turn on the packs this one needs")
    var enableRequired = false

    func resolution(_ onConflict: ConflictStrategy, context: OutputContext) throws -> CLIPackResolution {
        var resolution: CLIPackResolution = enableRequired ? .enableRequired : []
        switch onConflict {
        case .fail: break
        case .replace: resolution.insert(.replaceClashes)
        case .skip, .merge:
            throw packFailure(PackOptions.Problem(message: "Packs take --on-conflict fail or replace, not \(onConflict.rawValue)."), context: context)
        }
        return resolution
    }
}

/// `name=value`, where the value may be `@file` to read it from a file.
func packOptionChanges(_ settings: [String], context: OutputContext) throws -> [(name: String, value: String)] {
    try settings.map { setting in
        let parts = setting.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty else {
            throw packFailure(PackOptions.Problem(message: "“\(setting)” isn't name=value."), context: context)
        }
        guard parts[1].hasPrefix("@"), parts[1].count > 1 else { return (parts[0], parts[1]) }
        let path = NSString(string: String(parts[1].dropFirst())).expandingTildeInPath
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw packFailure(PackOptions.Problem(message: "Couldn't read \(path)."), context: context)
        }
        return (parts[0], text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Report why a pack command stopped, and the exit code that says so.
func packFailure(_ error: Error, context: OutputContext) -> Error {
    // `KeyPathTool.reported` reports these two, for every command.
    if error is ExitCode || error is RulesChangedDuringEditError || error is RefusedChangeError { return error }
    let reported: CLIError = switch error {
    case let choice as CLIPackNeedsChoice:
        .conflict(choice.message, hint: hint(for: choice.fix), details: choice.details.isEmpty ? nil : choice.details)
    case let off as CLIPackNotInstalled:
        .validation(off.localizedDescription, hint: "Turn it on first with 'keypath-cli pack install', which also takes --setting.")
    case let managed as PackManagedCollectionError:
        .conflict(managed.description, hint: "Change it with 'keypath-cli pack' commands for \(managed.packName).")
    case let ambiguous as AmbiguousPackMatch:
        .ambiguous(ambiguous.description, matches: ambiguous.matches.map { "\($0.name) (id: \($0.id))" })
    case let ambiguous as AmbiguousCollectionMatch:
        .ambiguous(ambiguous.description, matches: ambiguous.matches.map { "\($0.name) (id: \($0.id))" })
    default:
        .validation(error is LocalizedError ? error.localizedDescription : "\(error)")
    }
    CLIOutput.writeError(reported, context: context)
    return reported.code.exitCode
}

private func hint(for fix: CLIPackResolution?) -> String {
    switch fix {
    case .some(.replaceClashes): "Nothing was changed. Add --on-conflict replace to go ahead and turn off what it clashes with."
    case .some(.keepSettings): "Nothing was changed. Add --keep-settings to keep your changes, or choose the settings in KeyPath."
    case .some(.enableRequired): "Nothing was changed. Add --enable-required to do that."
    default: "Nothing was changed."
    }
}

func packNotFound(_ query: String, facade: PacksFacade, context: OutputContext) async -> Error {
    let candidates = await facade.listPacks().flatMap { [$0.name, $0.id.replacingOccurrences(of: "com.keypath.pack.", with: "")] }
    let error = CLIError.notFound("Pack", query: query, listCommand: "keypath-cli pack list",
                                  suggestions: FuzzyMatch.suggestions(for: query, from: candidates))
    CLIOutput.writeError(error, context: context)
    return error.code.exitCode
}

func packOptionLines(_ options: [PackOptions.Option]) -> String {
    options.map { option in
        "  \(option.name) = \(option.value.isEmpty ? "(not set)" : option.value)"
            + (option.choices.isEmpty ? "" : "\n      choices: \(option.choices.joined(separator: ", "))")
    }
    .joined(separator: "\n")
}
