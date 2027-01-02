@testable import KeyPathAppKit

extension RuleQuestions {
    /// These questions, with failures going to `show`.
    func failing(_ show: @escaping @MainActor (_ message: String, _ whileLoading: Bool) -> Void) -> RuleQuestions {
        var questions = self
        questions.showFailure = show
        return questions
    }
}
