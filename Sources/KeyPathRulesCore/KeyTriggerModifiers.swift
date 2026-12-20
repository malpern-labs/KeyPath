import Foundation

/// The modifier keys a mapping's trigger depends on (ADR-049).
///
/// A mapping without this fires on its key whatever modifiers are held. With it,
/// the mapping fires only while every `required` modifier is held and no
/// `forbidden` one is; `optional` modifiers may be held and pass through to the
/// output. Required modifiers are hidden from the output for that key press.
/// With any other modifiers held, the key keeps its plain behaviour.
///
/// Modifiers are Kanata key names: `lmet`, `rmet`, `lctl`, `rctl`, `lalt`,
/// `ralt`, `lsft`, `rsft`.
public struct KeyTriggerModifiers: Codable, Equatable, Hashable, Sendable {
    public let required: Set<String>
    public let optional: Set<String>
    public let forbidden: Set<String>

    public init(required: Set<String>, optional: Set<String> = [], forbidden: Set<String> = []) {
        self.required = required
        self.optional = optional
        self.forbidden = forbidden
    }

    /// Left Command, with either Shift allowed and every other modifier keeping
    /// the original shortcut. The only shape the engine can run today.
    public static let leftCommandOptionalShift = KeyTriggerModifiers(
        required: ["lmet"], optional: ["lsft", "rsft"], forbidden: ["rmet", "lctl", "rctl", "lalt", "ralt"]
    )

    /// Whether the generator can render this trigger. Rendering is one exact
    /// shape until the engine has a general primitive (ADR-049 step 2).
    public var isRenderable: Bool {
        self == .leftCommandOptionalShift
    }

    /// The Kanata action for a renderable trigger: `output` while the trigger's
    /// modifiers match, the plain `input` key otherwise. This is the one form the
    /// session bridge admits (`left_command_trigger`), so it must not change
    /// without that check changing too.
    func kanataAction(input: String, output: String) -> String? {
        guard isRenderable else { return nil }
        return "(switch ((and (input real lmet) (not (input real rmet) (input real lctl) (input real rctl) "
            + "(input real lalt) (input real ralt)))) (unmod-consume (lmet) \(output)) break () \(input) break)"
    }
}
