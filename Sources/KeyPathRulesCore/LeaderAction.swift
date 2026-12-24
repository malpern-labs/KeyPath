import Foundation

/// The same typed action drives the picker, the hint and the generated output.
/// Always resolve imported actions against known choices before emitting syntax.
package struct LeaderAction: Identifiable, Sendable {
    package let action: KeyAction
    package let title: String
    package let symbol: String

    package var id: KeyAction {
        action
    }

    private init(_ key: String, _ title: String, _ symbol: String) {
        self.init(action: .keystroke(key: key), title: title, symbol: symbol)
    }

    package init(action: KeyAction, title: String, symbol: String) {
        self.action = action
        self.title = title
        self.symbol = symbol
    }

    package static let choices: [Self] = {
        // macOS editing shortcuts use Command, not the cross-platform Ctrl defaults.
        let keys: [Self] = [
            Self("left", String(localized: "Move Left"), "arrow.left"),
            Self("down", String(localized: "Move Down"), "arrow.down"),
            Self("up", String(localized: "Move Up"), "arrow.up"),
            Self("right", String(localized: "Move Right"), "arrow.right"),
            Self("M-left", String(localized: "Start of Line"), "arrow.left.to.line"),
            Self("M-right", String(localized: "End of Line"), "arrow.right.to.line"),
            Self("A-left", String(localized: "Previous Word"), "chevron.left.2"),
            Self("A-right", String(localized: "Next Word"), "chevron.right.2"),
            Self("pgup", String(localized: "Page Up"), "arrow.up.to.line"),
            Self("pgdn", String(localized: "Page Down"), "arrow.down.to.line"),
            Self("M-c", String(localized: "Copy"), "doc.on.doc"),
            Self("M-x", String(localized: "Cut"), "scissors"),
            Self("M-v", String(localized: "Paste"), "doc.on.clipboard"),
            Self("M-z", String(localized: "Undo"), "arrow.uturn.backward"),
            Self("M-S-z", String(localized: "Redo"), "arrow.uturn.forward"),
            Self("M-a", String(localized: "Select All"), "selection.pin.in.out"),
            Self("M-s", String(localized: "Save"), "square.and.arrow.down"),
            Self("M-f", String(localized: "Find"), "magnifyingglass"),
            Self("M-t", String(localized: "New Tab"), "plus.square"),
        ]
        let windows = RuleCollectionCatalog.windowMappings(for: .standard).compactMap { mapping -> Self? in
            let action = KanataBehaviorRenderer.parseActionString(mapping.action.kanataOutput)
            guard case .windowAction = action else { return nil }
            return Self(action: action, title: mapping.description ?? action.displayName, symbol: "macwindow")
        }
        let system = SystemActionInfo.allActions.filter(\.isSystemAction).map {
            Self(action: .systemAction(id: $0.id), title: $0.name, symbol: $0.sfSymbol)
        }
        return keys + windows + system
    }()

    package static func allows(_ action: KeyAction) -> Bool {
        if case let .launchApp(_, id?) = action {
            return !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
        }
        return choices.contains { $0.action == action }
    }

    package static func title(for action: KeyAction) -> String {
        choices.first { $0.action == action }?.title ?? action.displayName
    }
}
