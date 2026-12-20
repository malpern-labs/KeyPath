import Foundation

// MARK: - Lenient decoding

// Karabiner reads looser JSON than its own editor writes: one value where a list
// is allowed, and older forms of simple modifications. Real configs use both. A
// manipulator or simple modification that still cannot be read is skipped with a
// reason; it does not fail the file. Profiles and rule headers are still strict.

/// A list that may also be written as a single value.
@propertyWrapper
struct OneOrMany<Element: Decodable>: Decodable {
    var wrappedValue: [Element]?

    init(wrappedValue: [Element]?) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            wrappedValue = nil
        } else if (try? decoder.unkeyedContainer()) != nil {
            wrappedValue = try value.decode([Element].self)
        } else {
            wrappedValue = try [value.decode(Element.self)]
        }
    }
}

/// A list whose unreadable elements are left out and described in `$property`.
@propertyWrapper
struct SkippingUnreadable<Element: Decodable>: Decodable {
    var wrappedValue: [Element]?
    /// One line per element that could not be read.
    var projectedValue: [String] = []

    init(wrappedValue: [Element]?) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        if try decoder.singleValueContainer().decodeNil() {
            wrappedValue = nil
            return
        }
        var list = try decoder.unkeyedContainer()
        var elements: [Element] = []
        while !list.isAtEnd {
            do {
                try elements.append(list.decode(Element.self))
            } catch {
                projectedValue.append(karabinerUnreadableField(error, below: decoder.codingPath.count + 1))
                // A failed decode leaves the list where it was. Step past the
                // element, and stop if that fails too, so this can never loop.
                let position = list.currentIndex
                _ = try? list.decode(Unread.self)
                if list.currentIndex == position { break }
            }
        }
        wrappedValue = elements
    }

    /// Decodes from any JSON value, to step past an unreadable element.
    private struct Unread: Decodable {
        init(from _: Decoder) {}
    }
}

extension KeyedDecodingContainer {
    func decode<T>(_: OneOrMany<T>.Type, forKey key: Key) throws -> OneOrMany<T> {
        try decodeIfPresent(OneOrMany<T>.self, forKey: key) ?? OneOrMany(wrappedValue: nil)
    }

    func decode<T>(_: SkippingUnreadable<T>.Type, forKey key: Key) throws -> SkippingUnreadable<T> {
        try decodeIfPresent(SkippingUnreadable<T>.self, forKey: key) ?? SkippingUnreadable(wrappedValue: nil)
    }
}

/// Names the field a decoding error points at, such as `to.modifiers`.
func karabinerUnreadableField(_ error: Error, below depth: Int = 0) -> String {
    let context: DecodingError.Context? = switch error as? DecodingError {
    case let .typeMismatch(_, context), let .valueNotFound(_, context), let .dataCorrupted(context): context
    case let .keyNotFound(key, context):
        DecodingError.Context(codingPath: context.codingPath + [key], debugDescription: "")
    default: nil
    }
    let names = (context?.codingPath ?? []).dropFirst(depth).filter { $0.intValue == nil }.map(\.stringValue)
    return names.isEmpty ? String(localized: "(not an object)") : names.joined(separator: ".")
}

// MARK: - Karabiner JSON Decodable Models

/// Root of a Karabiner-Elements configuration file.
/// Mirrors the structure of `~/.config/karabiner/karabiner.json`.
struct KarabinerConfig: Decodable {
    let profiles: [KarabinerProfile]

    private enum CodingKeys: String, CodingKey {
        case profiles
        case title
        case description
        case rules
        case manipulators
    }

    /// Also reads the two files people keep beside `karabiner.json`: a rule
    /// collection (`title` and `rules`) and a single rule (`description` and
    /// `manipulators`). Each becomes one profile.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.profiles) {
            profiles = try container.decode([KarabinerProfile].self, forKey: .profiles)
        } else if container.contains(.rules) {
            let title = try? container.decodeIfPresent(String.self, forKey: .title)
            let rules = try KarabinerComplexModifications(from: decoder)
            profiles = [KarabinerProfile(name: title ?? KarabinerProfile.unnamed, complexModifications: rules)]
        } else if container.contains(.manipulators) {
            let rule = try KarabinerRule(from: decoder)
            profiles = [KarabinerProfile(
                name: rule.description ?? KarabinerProfile.unnamed,
                complexModifications: KarabinerComplexModifications(rules: [rule])
            )]
        } else {
            profiles = try container.decode([KarabinerProfile].self, forKey: .profiles)
        }
    }
}

// MARK: - Profile

struct KarabinerProfile: Decodable {
    static let unnamed = "Unnamed profile"

    let name: String
    let selected: Bool?
    let simpleModifications: [KarabinerSimpleModification]?
    /// Simple modifications that could not be read, one line each.
    let unreadableSimpleModifications: [String]
    let complexModifications: KarabinerComplexModifications?

    private enum CodingKeys: String, CodingKey {
        case name
        case selected
        case simpleModifications = "simple_modifications"
        case complexModifications = "complex_modifications"
    }

    init(name: String, complexModifications: KarabinerComplexModifications) {
        self.name = name
        selected = true
        simpleModifications = nil
        unreadableSimpleModifications = []
        self.complexModifications = complexModifications
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? Self.unnamed
        selected = try? container.decodeIfPresent(Bool.self, forKey: .selected)
        complexModifications = try container.decodeIfPresent(KarabinerComplexModifications.self, forKey: .complexModifications)

        // Oldest form: an object from key name to key name.
        if let pairs = try? container.decodeIfPresent([String: String].self, forKey: .simpleModifications) {
            simpleModifications = pairs.sorted { $0.key < $1.key }.map { from, to in
                KarabinerSimpleModification(
                    from: .init(keyCode: from), to: [.init(keyCode: to)]
                )
            }
            unreadableSimpleModifications = []
        } else {
            let list = try container.decode(
                SkippingUnreadable<KarabinerSimpleModification>.self, forKey: .simpleModifications
            )
            simpleModifications = list.wrappedValue
            unreadableSimpleModifications = list.projectedValue
        }
    }
}

// MARK: - Simple Modifications

struct KarabinerSimpleModification: Decodable {
    let from: KarabinerSimpleKey
    let to: [KarabinerSimpleKey]

    private enum CodingKeys: String, CodingKey {
        case from
        case to
    }

    init(from: KarabinerSimpleKey, to: [KarabinerSimpleKey]) {
        self.from = from
        self.to = to
    }

    /// `to` was a single object before Karabiner made it a list.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        from = try container.decode(KarabinerSimpleKey.self, forKey: .from)
        to = try container.decode(OneOrMany<KarabinerSimpleKey>.self, forKey: .to).wrappedValue ?? []
    }

    struct KarabinerSimpleKey: Decodable {
        let keyCode: String?
        let consumerKeyCode: String?
        let pointingButton: String?
        let modifiers: SimpleModifiers?

        /// Only bare keys can be represented in a simple remap. Treat unrecognized
        /// modifier shapes as unsupported for this remap without losing its siblings.
        struct SimpleModifiers: Decodable {
            let isEmpty: Bool

            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let list = try? value.decode([String].self) {
                    isEmpty = list.isEmpty
                } else if let groups = try? value.decode([String: [String]].self) {
                    isEmpty = groups.allSatisfy { name, list in
                        (name == "mandatory" || name == "optional") && list.isEmpty
                    }
                } else {
                    isEmpty = false
                }
            }
        }

        private enum CodingKeys: String, CodingKey {
            case keyCode = "key_code"
            case consumerKeyCode = "consumer_key_code"
            case pointingButton = "pointing_button"
            case modifiers
        }

        init(keyCode: String) {
            self.keyCode = keyCode
            consumerKeyCode = nil
            pointingButton = nil
            modifiers = nil
        }
    }
}

// MARK: - Complex Modifications

struct KarabinerComplexModifications: Decodable {
    let rules: [KarabinerRule]?

    private enum CodingKeys: String, CodingKey {
        case rules
    }
}

extension KarabinerComplexModifications {
    init(rules: [KarabinerRule]) {
        self.rules = rules
    }
}

struct KarabinerRule: Decodable {
    let description: String?
    /// Manipulators that could not be read are listed in `$manipulators`.
    @SkippingUnreadable var manipulators: [KarabinerManipulator]?
    let enabled: Bool?
}

// MARK: - Manipulator

struct KarabinerManipulator: Decodable {
    let type: String?
    let from: KarabinerFrom?
    @OneOrMany var to: [KarabinerTo]?
    @OneOrMany var toIfAlone: [KarabinerTo]?
    @OneOrMany var toIfHeldDown: [KarabinerTo]?
    @OneOrMany var toAfterKeyUp: [KarabinerTo]?
    let toDelayedAction: KarabinerDelayedAction?
    let conditions: [KarabinerCondition]?
    let parameters: KarabinerManipulatorParameters?

    private enum CodingKeys: String, CodingKey {
        case type
        case from
        case to
        case toIfAlone = "to_if_alone"
        case toIfHeldDown = "to_if_held_down"
        case toAfterKeyUp = "to_after_key_up"
        case toDelayedAction = "to_delayed_action"
        case conditions
        case parameters
    }
}

struct KarabinerDelayedAction: Decodable {
    @OneOrMany var toIfInvoked: [KarabinerTo]?
    @OneOrMany var toIfCanceled: [KarabinerTo]?

    private enum CodingKeys: String, CodingKey {
        case toIfInvoked = "to_if_invoked"
        case toIfCanceled = "to_if_canceled"
    }
}

struct KarabinerManipulatorParameters: Decodable {
    let basicToIfAloneTimeoutMilliseconds: Int?
    let basicToIfHeldDownThresholdMilliseconds: Int?
    let basicToDelayedActionDelayMilliseconds: Int?
    let basicSimultaneousThresholdMilliseconds: Int?

    private enum CodingKeys: String, CodingKey {
        case basicToIfAloneTimeoutMilliseconds = "basic.to_if_alone_timeout_milliseconds"
        case basicToIfHeldDownThresholdMilliseconds = "basic.to_if_held_down_threshold_milliseconds"
        case basicToDelayedActionDelayMilliseconds = "basic.to_delayed_action_delay_milliseconds"
        case basicSimultaneousThresholdMilliseconds = "basic.simultaneous_threshold_milliseconds"
    }
}

// MARK: - From

struct KarabinerFrom: Decodable {
    let keyCode: String?
    let consumerKeyCode: String?
    let pointingButton: String?
    let modifiers: KarabinerModifiers?
    let simultaneous: [KarabinerSimultaneousKey]?
    let simultaneousOptions: KarabinerSimultaneousOptions?

    private enum CodingKeys: String, CodingKey {
        case keyCode = "key_code"
        case consumerKeyCode = "consumer_key_code"
        case pointingButton = "pointing_button"
        case modifiers
        case simultaneous
        case simultaneousOptions = "simultaneous_options"
    }
}

struct KarabinerSimultaneousKey: Decodable {
    let keyCode: String?
    let consumerKeyCode: String?

    private enum CodingKeys: String, CodingKey {
        case keyCode = "key_code"
        case consumerKeyCode = "consumer_key_code"
    }
}

struct KarabinerSimultaneousOptions: Decodable {
    let detectKeyDownUninterruptedly: Bool?
    let keyDownOrder: String?
    let keyUpOrder: String?
    let keyUpWhen: String?
    @OneOrMany var toAfterKeyUp: [KarabinerTo]?

    private enum CodingKeys: String, CodingKey {
        case detectKeyDownUninterruptedly = "detect_key_down_uninterruptedly"
        case keyDownOrder = "key_down_order"
        case keyUpOrder = "key_up_order"
        case keyUpWhen = "key_up_when"
        case toAfterKeyUp = "to_after_key_up"
    }
}

// MARK: - To

struct KarabinerTo: Decodable {
    let keyCode: String?
    let consumerKeyCode: String?
    let pointingButton: String?
    let shellCommand: String?
    let selectInputSource: KarabinerInputSource?
    let setVariable: KarabinerSetVariable?
    let mouseKey: KarabinerMouseKey?
    @OneOrMany var modifiers: [String]?
    let conditions: [KarabinerCondition]?
    let lazy: Bool?
    let `repeat`: Bool?
    let halt: Bool?
    let holdDownMilliseconds: Int?

    private enum CodingKeys: String, CodingKey {
        case keyCode = "key_code"
        case consumerKeyCode = "consumer_key_code"
        case pointingButton = "pointing_button"
        case shellCommand = "shell_command"
        case selectInputSource = "select_input_source"
        case setVariable = "set_variable"
        case mouseKey = "mouse_key"
        case modifiers
        case conditions
        case lazy
        case `repeat`
        case halt
        case holdDownMilliseconds = "hold_down_milliseconds"
    }
}

struct KarabinerInputSource: Decodable {
    let language: String?
    let inputSourceId: String?
    let inputModeId: String?

    private enum CodingKeys: String, CodingKey {
        case language
        case inputSourceId = "input_source_id"
        case inputModeId = "input_mode_id"
    }
}

struct KarabinerSetVariable: Decodable {
    let name: String
    let value: KarabinerVariableValue

    private enum CodingKeys: String, CodingKey {
        case name
        case value
    }
}

/// Karabiner variable values can be Int, String, or Bool.
enum KarabinerVariableValue: Decodable, Equatable {
    case int(Int)
    case string(String)
    case bool(Bool)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intVal = try? container.decode(Int.self) {
            self = .int(intVal)
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let strVal = try? container.decode(String.self) {
            self = .string(strVal)
        } else {
            throw DecodingError.typeMismatch(
                KarabinerVariableValue.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Expected Int, String, or Bool for variable value"
                )
            )
        }
    }

    /// Returns true if this value represents an "on" state (1, true, or non-empty string).
    var isOn: Bool {
        switch self {
        case let .int(v): v != 0
        case let .bool(v): v
        case let .string(v): !v.isEmpty && v != "0"
        }
    }
}

struct KarabinerMouseKey: Decodable {
    let x: Int?
    let y: Int?
    let verticalWheel: Int?
    let horizontalWheel: Int?
    let speedMultiplier: Double?

    private enum CodingKeys: String, CodingKey {
        case x, y
        case verticalWheel = "vertical_wheel"
        case horizontalWheel = "horizontal_wheel"
        case speedMultiplier = "speed_multiplier"
    }
}

// MARK: - Modifiers

struct KarabinerModifiers: Decodable {
    @OneOrMany var mandatory: [String]?
    @OneOrMany var optional: [String]?
}

// MARK: - Conditions

struct KarabinerCondition: Decodable {
    let type: String
    let bundleIdentifiers: [String]?
    let filePaths: [String]?
    /// Variable name and value, for `variable_if` and `variable_unless`.
    let name: String?
    let value: KarabinerVariableValue?

    private enum CodingKeys: String, CodingKey {
        case type, name, value
        case bundleIdentifiers = "bundle_identifiers"
        case filePaths = "file_paths"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        bundleIdentifiers = try container.decodeIfPresent([String].self, forKey: .bundleIdentifiers)
        filePaths = try container.decodeIfPresent([String].self, forKey: .filePaths)
        // Other condition types reuse these names with other shapes.
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        value = try? container.decodeIfPresent(KarabinerVariableValue.self, forKey: .value)
    }
}

// MARK: - Parameters

/// Profile-level and complex-modification-level parameters share the same shape.
typealias KarabinerParameters = KarabinerManipulatorParameters
