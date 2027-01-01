import KeyPathCore

/// Decides when one key or shortcut has been pressed, from the presses a capture streams.
/// A modifier arrives on its own before the key it belongs to, so it only counts once it is let go.
struct SingleKeyCapture {
    enum Step: Equatable {
        case wait
        case cancel
        case take(KeyPress)
    }

    private static let modifiers: Set<Int64> = [54, 55, 56, 58, 59, 60, 61, 62]

    private var held: Set<Int64> = []
    private var lone: KeyPress?

    mutating func pressed(_ key: KeyPress) -> Step {
        if key.keyCode == 53, key.modifiers.isEmpty { return .cancel }
        guard Self.modifiers.contains(key.keyCode) else { return .take(key) }
        lone = held.isEmpty ? key : nil
        held.insert(key.keyCode)
        return .wait
    }

    /// The modifier to use, when it was pressed and let go with nothing else.
    mutating func released(_ keyCode: Int64) -> KeyPress? {
        held.remove(keyCode)
        guard let key = lone, key.keyCode == keyCode else { return nil }
        lone = nil
        return key
    }
}
