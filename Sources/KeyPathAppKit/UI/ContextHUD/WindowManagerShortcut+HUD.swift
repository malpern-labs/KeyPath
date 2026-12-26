import KeyPathRulesCore

extension WindowManagerShortcut.Kind {
    /// The list's headings. Layout, float and full screen are often one row each, so they share one.
    enum Section: Int {
        case focus, move, goToWorkspace, sendToWorkspace, resize, layout, other

        var title: String {
            switch self {
            case .focus: String(localized: "Focus")
            case .move: String(localized: "Move")
            case .goToWorkspace: String(localized: "Go to workspace")
            case .sendToWorkspace: String(localized: "Send to workspace")
            case .resize: String(localized: "Resize")
            case .layout: String(localized: "Layout")
            case .other: String(localized: "Other")
            }
        }
    }

    var section: Section {
        switch self {
        case .focus: .focus
        case .move: .move
        case .goToWorkspace: .goToWorkspace
        case .sendToWorkspace: .sendToWorkspace
        case .resize: .resize
        case .layout, .float, .fullScreen: .layout
        case .other: .other
        }
    }
}

extension WindowManagerShortcut {
    var symbol: String {
        // A boxed arrow moves the window; a plain one only looks that way.
        if let direction { return kind == .move ? "arrow.\(direction.rawValue).square" : "arrow.\(direction.rawValue)" }
        return switch kind {
        case .focus, .move: "macwindow"
        case .goToWorkspace: "square.stack"
        case .sendToWorkspace: "rectangle.stack.badge.plus"
        case .resize: "arrow.left.and.right"
        case .layout: "rectangle.split.2x1"
        case .float: "macwindow.on.rectangle"
        case .fullScreen: "arrow.up.left.and.arrow.down.right"
        case .other: "ellipsis"
        }
    }

    /// A word that fits on a keycap, where it says more than the symbol.
    var keycapWord: String? {
        switch kind {
        case .focus, .goToWorkspace: shortName
        case .sendToWorkspace: shortName.map { "→\($0)" }
        // "join-with down" becomes "join".
        case .resize, .layout, .other: shortName ?? title.split { $0 == " " || $0 == "-" }.first.map(String.init)
        case .move, .float, .fullScreen: nil
        }
    }
}
