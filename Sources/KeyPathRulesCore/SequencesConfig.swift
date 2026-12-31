//
//  SequencesConfig.swift
//  KeyPath
//
//  Created by Claude Code on 2026-01-09.
//  MAL-45: Kanata Sequences (defseq) UI Support
//

import Foundation
import KeyPathCore

/// Configuration for key sequences (defseq)
public struct SequencesConfig: Codable, Equatable, Sendable {
    public static let minimumPauseLimitMs = 300
    public static let maximumPauseLimitMs = 2000
    public static let defaultPauseLimitMs = 500
    public static let pauseLimitStepMs = 50

    /// Only the keys after Leader belong to a path.
    public var sequences: [SequenceDefinition]

    /// Maximum pause in milliseconds after the most recent sequence key.
    /// Shared by all paths entered through Leader.
    public var globalTimeout: Int

    public init(
        sequences: [SequenceDefinition] = [],
        globalTimeout: Int = Self.defaultPauseLimitMs
    ) {
        self.sequences = sequences
        self.globalTimeout = globalTimeout
    }

    // MARK: - Saved format

    private enum CodingKeys: String, CodingKey {
        case sequences, globalTimeout
        /// Written since 1.6. KeyPath 1.5 saved Space in front of its presets to
        /// stand for Leader, so a file without this marker can contain that Space.
        case pathsStartAfterLeader
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sequences = try container.decode([SequenceDefinition].self, forKey: .sequences)
        globalTimeout = try container.decode(Int.self, forKey: .globalTimeout)
        if try container.decodeIfPresent(Bool.self, forKey: .pathsStartAfterLeader) != true {
            removeSpaceStandingForLeader()
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sequences, forKey: .sequences)
        try container.encode(globalTimeout, forKey: .globalTimeout)
        try container.encode(true, forKey: .pathsStartAfterLeader)
    }

    /// Keep a path as saved when the shorter one would clash with another:
    /// a clash stops every configuration save, not just this shortcut.
    private mutating func removeSpaceStandingForLeader() {
        for index in sequences.indices where sequences[index].keys.count > 1 && sequences[index].kanataKeys[0] == "spc" {
            var candidate = self
            candidate.sequences[index].keys.removeFirst()
            if candidate.detectConflicts().count <= detectConflicts().count { self = candidate }
        }
    }

    // MARK: - Validation

    /// Validates whether the sequence pause limit is within the supported range.
    public var isValidTimeout: Bool {
        globalTimeout >= Self.minimumPauseLimitMs
            && globalTimeout <= Self.maximumPauseLimitMs
    }

    /// Safe value for runtime generation when persisted or imported data predates validation.
    public var clampedPauseLimitMs: Int {
        min(max(globalTimeout, Self.minimumPauseLimitMs), Self.maximumPauseLimitMs)
    }

    /// The same Leader that owns the base key starts every managed path.
    /// Turning it off leaves the paths editable without reserving another key.
    /// A link to a layer that is off stays saved, and works again when the layer
    /// returns. Until then it must not stop unrelated rule changes. The editor
    /// tells the user which layer to turn on.
    package static func active(in collections: [RuleCollection], leader: LeaderKeyPreference?) -> Self? {
        guard leader?.enabled == true,
              var config = collections.lazy.filter(\.isEnabled).compactMap(\.configuration.sequencesConfig).first
        else { return nil }
        let layers = KanataConfiguration.sequenceLayers(in: collections)
        config.sequences.removeAll { $0.targetLayer.map(layers.contains) == false }
        return config.destinations.isEmpty ? nil : config
    }

    /// Named branches are editor metadata. Only completed paths go to Kanata.
    package var destinations: [SequenceDefinition] {
        sequences.filter { $0.action != .group }
    }

    // MARK: - Preset Factory

    /// Default preset sequences (Window Management, App Launcher, Navigation)
    public static var defaultPresets: SequencesConfig {
        SequencesConfig(
            sequences: [
                .windowManagementPreset,
                .appLauncherPreset,
                .navigationPreset
            ],
            globalTimeout: defaultPauseLimitMs
        )
    }

    // MARK: - Conflict Detection

    /// Detect conflicts between sequences
    public func detectConflicts() -> [SequenceConflict] {
        var conflicts: [SequenceConflict] = []
        let paths = sequences.map(\.kanataKeys)

        for i in 0 ..< sequences.count {
            for j in (i + 1) ..< sequences.count {
                let seq1 = sequences[i]
                let seq2 = sequences[j]

                // Same keys → conflict
                if paths[i] == paths[j] {
                    conflicts.append(SequenceConflict(
                        sequence1: seq1,
                        sequence2: seq2,
                        type: .sameKeys
                    ))
                } else if paths[i].starts(with: paths[j]) && seq2.action != .group
                    || paths[j].starts(with: paths[i]) && seq1.action != .group
                {
                    // Prefix overlap (one is prefix of another) - only check if not identical
                    conflicts.append(SequenceConflict(
                        sequence1: seq1,
                        sequence2: seq2,
                        type: .prefixOverlap
                    ))
                }
            }
        }

        return conflicts
    }

    /// Whether there are any conflicts between sequences
    public var hasConflicts: Bool {
        !detectConflicts().isEmpty
    }
}

// MARK: - SequenceDefinition

/// Single sequence definition
public struct SequenceDefinition: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var keys: [String] // e.g., ["w"]
    public var action: SequenceAction
    public var description: String?

    /// An unmodified layer stays linked. A customized one inherits the
    /// original mapping for every slot not mentioned here.
    private var overrides: [String: SequenceOverride]?
    package var bindings: [String: SequenceOverride] {
        get { overrides ?? [:] }
        set { overrides = newValue.isEmpty ? nil : newValue }
    }

    public init(
        id: UUID = UUID(),
        name: String,
        keys: [String],
        action: SequenceAction,
        description: String? = nil
    ) {
        self.id = id
        self.name = name
        self.keys = keys
        self.action = action
        self.description = description
    }

    // MARK: - Validation

    public static let keyChoices = ["space"] + "abcdefghijklmnopqrstuvwxyz0123456789;,./[]-=".map(String.init)
    private static let choicesByKey = Dictionary(uniqueKeysWithValues: keyChoices.map { (sourceKey($0), $0) })

    /// Layer mappings can use a literal or the equivalent Kanata token.
    /// Compare both spellings as the same key, including in defsrc.
    static func normalizedToken(_ input: String) -> String {
        switch input {
        case "-": "min"
        case "=": "eql"
        case "`": "grv"
        default: input
        }
    }

    package static func sourceKey(_ input: String) -> String {
        normalizedToken(KanataKeyConverter.convertToKanataKey(input))
    }

    package static func keyChoice(for key: String) -> String {
        choicesByKey[sourceKey(key)] ?? key
    }

    package var kanataKeys: [String] {
        keys.map(Self.sourceKey)
    }

    var virtualKey: String {
        "kp-seq-" + id.uuidString.lowercased()
    }

    public var targetLayer: RuleCollectionLayer? {
        guard case let .activateLayer(layer) = action else { return nil }
        return RuleCollectionLayer(kanataName: layer.kanataName)
    }

    private static let pathPrefix = "kp-path-"

    /// These one-shot layers are private to a shortcut. Only the engine
    /// should see their identifier, including when it reports a layer change.
    package static func isPathLayer(_ name: String) -> Bool {
        name.lowercased().hasPrefix(pathPrefix) && UUID(uuidString: String(name.dropFirst(pathPrefix.count))) != nil
    }

    package var destinationLayer: String? {
        guard let targetLayer else { return nil }
        return bindings.isEmpty ? targetLayer.kanataName : Self.pathPrefix + id.uuidString.lowercased()
    }

    public var isValid: Bool {
        guard (1 ... 5).contains(keys.count), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              kanataKeys.allSatisfy({ Self.choicesByKey[$0] != nil }) else { return false }
        switch action {
        case .group: return keys.count < 5 && bindings.isEmpty
        case let .perform(action): return bindings.isEmpty && LeaderAction.allows(action)
        case .activateLayer: break
        }
        guard let layer = targetLayer?.kanataName, layer != "launcher" || bindings.isEmpty else { return false }
        return layer != "base" && !layer.isEmpty
            && layer.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
            && bindings.allSatisfy { key, edit in
                guard Self.choicesByKey[key] != nil else { return false }
                switch edit {
                case .omit: return true
                case let .original(source): return Self.choicesByKey[source] != nil
                case let .perform(action): return LeaderAction.allows(action)
                }
            }
    }

    /// Human-readable key sequence (e.g., "Space → W")
    public var prettyKeys: String {
        keys.map(\.capitalized).joined(separator: " → ")
    }

    // MARK: - Presets

    /// Preset: Window Management (Leader → W)
    public static var windowManagementPreset: SequenceDefinition {
        SequenceDefinition(
            id: UUID(uuidString: "5EEE0000-0000-0000-0000-000000000001")!,
            name: "Window Management",
            keys: ["w"],
            action: .activateLayer(.custom("window")),
            description: "Activate window snapping layer"
        )
    }

    /// Preset: Navigation (Leader → N)
    public static var navigationPreset: SequenceDefinition {
        SequenceDefinition(
            id: UUID(uuidString: "5EEE0000-0000-0000-0000-000000000003")!,
            name: "Navigation",
            keys: ["n"],
            action: .activateLayer(.navigation),
            description: "Activate Vim navigation layer"
        )
    }

    /// Preset: App Launcher (Leader → A)
    public static var appLauncherPreset: SequenceDefinition {
        SequenceDefinition(
            id: UUID(uuidString: "5EEE0000-0000-0000-0000-000000000002")!,
            name: "App Launcher",
            keys: ["a"],
            action: .activateLayer(.custom("launcher")),
            description: "Activate app launcher layer"
        )
    }
}

// MARK: - SequenceAction

/// Action triggered by sequence completion
public enum SequenceAction: Codable, Equatable, Sendable {
    case activateLayer(RuleCollectionLayer)
    case group
    case perform(KeyAction)

    /// Human-readable action description
    public var displayName: String {
        switch self {
        case let .activateLayer(layer):
            String(localized: "Use \(layer.displayName) for one key")
        case .group: String(localized: "Group")
        case let .perform(action): LeaderAction.title(for: action)
        }
    }
}

/// A moved key references the original, generated expression so Shift,
/// device overrides and tap/hold behavior survive a change of key.
package enum SequenceOverride: Codable, Equatable, Sendable {
    case omit
    case original(String)
    case perform(KeyAction)
}

// MARK: - SequenceConflict

/// Conflict between two sequences
public struct SequenceConflict: Identifiable {
    public var id: [UUID] {
        [sequence1.id, sequence2.id]
    }

    public let sequence1: SequenceDefinition
    public let sequence2: SequenceDefinition
    public let type: ConflictType

    public enum ConflictType {
        case sameKeys // Exact same key sequence
        case prefixOverlap // One complete path starts another
    }

    /// Human-readable conflict description
    public var description: String {
        switch type {
        case .sameKeys:
            String(localized: "'\(sequence1.name)' and '\(sequence2.name)' use the same keys: \(sequence1.prettyKeys)")
        case .prefixOverlap:
            String(localized: "One of the sequences '\(sequence1.name)' and '\(sequence2.name)' starts with the other. Change one of them.")
        }
    }
}
