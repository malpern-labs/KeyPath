import Foundation
import KeyPathCLISupport
import KeyPathRulesCore

extension CLIError {
    static func ruleEdit(_ failure: any RuleEditFailure) -> CLIError {
        if failure is RuleSaveRecoveryError {
            return .conflict(failure.localizedDescription, hint: "Check the saved rules before retrying. Recovery may be necessary.")
        }
        return .validation(failure.localizedDescription, hint: "Nothing was written.")
    }
}
