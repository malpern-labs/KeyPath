import Foundation
import KeyPathRulesCore
import Testing

@Suite("Caps Word options")
struct CapsWordOptionsTests {
    private func lists(_ action: String) -> (shifted: [String], kept: [String]) {
        let groups = action.components(separatedBy: "(").dropFirst(2).map {
            $0.replacingOccurrences(of: ")", with: "").split(separator: " ").map(String.init)
        }
        return (groups[0], groups[1])
    }

    @Test func defaultsCapitalizeLettersAndTypeUnderscore() {
        let action = CapsWordOptions().kanataAction
        #expect(action.hasPrefix("(caps-word-custom-toggle 3000 "))
        let (shifted, kept) = lists(action)
        #expect(shifted.count == 27)
        #expect(shifted.contains("min"))
        #expect(!kept.contains("min"))
    }

    @Test func heldShiftNeverEndsCapsWord() {
        let (_, kept) = lists(CapsWordOptions().kanataAction)
        #expect(kept.contains("lsft") && kept.contains("rsft"))
    }

    @Test func hyphenKeepsGoingUnshiftedWhenUnderscoreIsOff() {
        let (shifted, kept) = lists(CapsWordOptions(underscoreForHyphen: false).kanataAction)
        #expect(!shifted.contains("min"))
        #expect(kept.contains("min"))
    }

    @Test(arguments: [(0, 1000), (500, 1000), (4000, 4000), (60000, 10000)])
    func timeoutIsClamped(input: Int, expected: Int) {
        #expect(CapsWordOptions(timeoutMs: input).kanataAction.hasPrefix("(caps-word-custom-toggle \(expected) "))
    }

    @Test func missingFieldsDecodeToDefaults() throws {
        let decoded = try JSONDecoder().decode(CapsWordOptions.self, from: Data("{}".utf8))
        #expect(decoded == CapsWordOptions())
    }

    @Test func olderSavedOptionsDoNotEnablePhysicalTrigger() throws {
        let decoded = try JSONDecoder().decode(CapsWordOptions.self,
                                               from: Data(#"{"timeoutMs":5000,"underscoreForHyphen":false}"#.utf8))
        #expect(!decoded.bothShiftTrigger)
        #expect(decoded.timeoutMs == 5000)
        #expect(!decoded.underscoreForHyphen)
    }

    @Test func physicalTriggerSurvivesSaving() throws {
        let options = CapsWordOptions(timeoutMs: 7000, underscoreForHyphen: false, bothShiftTrigger: true)
        let decoded = try JSONDecoder().decode(CapsWordOptions.self, from: JSONEncoder().encode(options))
        #expect(decoded == options)
    }
}
