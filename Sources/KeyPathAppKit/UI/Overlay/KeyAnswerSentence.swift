import Foundation
import KeyPathRulesCore

/// How what a key does is worded: "When tapped Z, when held Left Option".
@MainActor
enum KeyAnswerSentence {
    static func lead(_ trigger: KeyAnswer.Trigger, isFirst: Bool) -> String {
        switch trigger {
        case .tap: isFirst ? String(localized: "When tapped") : String(localized: "when tapped")
        case .hold: isFirst ? String(localized: "When held") : String(localized: "when held")
        case .repeatedTap(2): String(localized: "when tapped twice")
        case let .repeatedTap(count): String(localized: "when tapped \(count) times")
        case .withShift: String(localized: "with Shift")
        case .withControl: String(localized: "with Control")
        }
    }

    /// A lone modifier is named with its side, which its symbol does not show.
    static func action(_ action: KeyAction) -> String {
        let parsed = KanataBehaviorRenderer.parseActionString(action.kanataOutput)
        if case let .keystroke(key) = parsed {
            switch KanataKeyConverter.convertToKanataKey(key) {
            case "lalt": return String(localized: "Left Option")
            case "ralt": return String(localized: "Right Option")
            case "lmet": return String(localized: "Left Command")
            case "rmet": return String(localized: "Right Command")
            case "lctl": return String(localized: "Left Control")
            case "rctl": return String(localized: "Right Control")
            case "lsft": return String(localized: "Left Shift")
            case "rsft": return String(localized: "Right Shift")
            case "esc": return String(localized: "Escape")
            case "spc": return String(localized: "Space")
            case "ret": return String(localized: "Return")
            case "tab": return String(localized: "Tab")
            case "bspc": return String(localized: "Delete")
            case "caps": return String(localized: "Caps Lock")
            default: break
            }
        }
        if let layer = KeycapActionLegend(trigger: .tap, action: parsed).targetLayer {
            return String(localized: "the \(LayerInfo.displayName(for: layer)) layer")
        }
        return action.ruleListLabel
    }

    static func text(_ answer: KeyAnswer) -> String {
        answer.parts.enumerated().map { index, part in
            "\(lead(part.trigger, isFirst: index == 0)) \(action(part.action))"
        }.joined(separator: ", ")
    }
}
