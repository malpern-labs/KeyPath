import ArgumentParser
import KeyPathCLICommon

let ruleLayerHelp: ArgumentHelp = "Layer of the rule (default: base, or else the first layer with a rule for this key)"

/// Report that the key has no rule there, and where it does have one. Returns the exit code to throw.
func reportingMissingRule(
    _ input: String, layer: String?, otherLayers: [String], context: OutputContext
) -> ExitCode {
    let error = missingRule(input, layer: layer, otherLayers: otherLayers)
    CLIOutput.writeError(error, context: context)
    return error.code.exitCode
}

func missingRule(_ input: String, layer: String?, otherLayers: [String]) -> CLIError {
    guard let layer, !otherLayers.isEmpty else {
        return .notFound("Rule", query: input, listCommand: "keypath-cli rule list")
    }
    return CLIError(
        code: .notFound,
        message: "Rule not found: '\(input)' on layer '\(layer)'",
        hint: "This key has a rule on: \(otherLayers.joined(separator: ", "))",
        details: ["query: '\(input)'", "layer: '\(layer)'"], docsUrl: nil
    )
}

struct Rule: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rule",
        abstract: "Manage custom key remappings",
        subcommands: [
            RuleList.self,
            RuleAdd.self,
            RuleRemove.self,
            RuleShow.self,
            RuleEnable.self,
            RuleDisable.self,
            RuleEnsure.self,
        ]
    )
}
