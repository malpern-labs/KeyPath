/// Something the floating keyboard gets out of the way of for now, because it floats above every window.
enum WindowInTheWay {
    case settings, settingsSheet, packPage, setup, tour, update, help
    /// A permission window, or an app the person chose to keep the keyboard away from.
    case otherApp

    /// The keyboard can't be shown again over these, even by its shortcut.
    var keepsKeyboardAway: Bool {
        self == .settingsSheet || self == .otherApp
    }
}

/// The one record of who is keeping the keyboard hidden for now. Each window gives back only
/// what it took: if it closes while a later one is still open, the later one gives it back.
struct OverlayHolds {
    private var holds: [(window: WindowInTheWay, hidKeyboard: Bool)] = []

    var isEmpty: Bool {
        holds.isEmpty
    }

    var keepKeyboardAway: Bool {
        holds.contains { $0.window.keepsKeyboardAway }
    }

    func contains(_ window: WindowInTheWay) -> Bool {
        holds.contains { $0.window == window }
    }

    /// - Parameter isShowing: The keyboard is on screen because the person wants it there.
    mutating func begin(_ window: WindowInTheWay, isShowing: Bool) {
        if let index = holds.firstIndex(where: { $0.window == window }) {
            holds[index].hidKeyboard = holds[index].hidKeyboard || isShowing
        } else {
            holds.append((window, isShowing))
        }
    }

    /// Returns whether the keyboard comes back now.
    mutating func end(_ window: WindowInTheWay) -> Bool {
        guard let index = holds.firstIndex(where: { $0.window == window }) else { return false }
        let hidKeyboard = holds.remove(at: index).hidKeyboard
        guard hidKeyboard, index < holds.endIndex else { return hidKeyboard }
        holds[index].hidKeyboard = true
        return false
    }

    /// The person closed the keyboard, so nothing brings it back.
    mutating func keyboardWasClosed() {
        for index in holds.indices {
            holds[index].hidKeyboard = false
        }
    }
}
