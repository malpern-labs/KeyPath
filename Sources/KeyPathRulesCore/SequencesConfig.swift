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

    /// Only an explicit choice may claim a physical key. The stored path begins
    /// *after* this key, independently of KeyPath's hold-for-navigation leader.
    public static let triggerKeys = ["ralt", "rctl"] + (13 ... 20).map { "f\($0)" }
    public var triggerKey: String?
    public var sequences: [SequenceDefinition]

    /// Maximum pause in milliseconds after the most recent sequence key.
    /// Shared by all paths entered through this trigger.
    public var globalTimeout: Int

    public init(
        sequences: [SequenceDefinition] = [],
        triggerKey: String? = nil,
        globalTimeout: Int = Self.defaultPauseLimitMs
    ) {
        self.sequences = sequences
        self.triggerKey = triggerKey
        self.globalTimeout = globalTimeout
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

    public var hasTrigger: Bool {
        guard let triggerKey else { return false }
        return Self.triggerKeys.contains(triggerKey)
    }

    /// Use the regular mapping path so admission, Caps reservations, defsrc
    /// and base layer rendering all see the same physical input.
    func triggerMapping(id: UUID) -> KeyMapping? {
        guard !sequences.isEmpty, let triggerKey, hasTrigger else { return nil }
        return KeyMapping(
            id: id, input: triggerKey,
            action: .rawKanata("(sequence \(clampedPauseLimitMs) hidden-suppressed)")
        )
    }

    public static func triggerLabel(_ key: String) -> String {
        switch key {
        case "ralt": String(localized: "Right Option")
        case "rctl": String(localized: "Right Control")
        default: key.uppercased()
        }
    }

    public func shortcutLabel(for sequence: SequenceDefinition) -> String {
        guard let triggerKey else { return sequence.prettyKeys }
        return "\(Self.triggerLabel(triggerKey)) → \(sequence.prettyKeys)"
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
                } else if paths[i].starts(with: paths[j]) || paths[j].starts(with: paths[i]) {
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
    public var keys: [String] // e.g., ["space", "w"]
    public var action: SequenceAction
    public var description: String?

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
    private static let choicesByKey = Dictionary(uniqueKeysWithValues: keyChoices.map {
        (KanataKeyConverter.convertToKanataKey($0), $0)
    })

    package static func keyChoice(for key: String) -> String {
        choicesByKey[KanataKeyConverter.convertToKanataKey(key)] ?? key
    }

    var kanataKeys: [String] {
        keys.map(KanataKeyConverter.convertToKanataKey)
    }

    var virtualKey: String {
        "kp-seq-" + id.uuidString.lowercased()
    }

    public var targetLayer: RuleCollectionLayer {
        switch action {
        case let .activateLayer(layer): RuleCollectionLayer(kanataName: layer.kanataName)
        }
    }

    public var isValid: Bool {
        let layer = targetLayer.kanataName
        return (1 ... 5).contains(keys.count) && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && kanataKeys.allSatisfy { Self.choicesByKey[$0] != nil }
            && layer != "base" && !layer.isEmpty
            && layer.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Human-readable key sequence (e.g., "Space → W")
    public var prettyKeys: String {
        keys.map(\.capitalized).joined(separator: " → ")
    }

    // MARK: - Presets

    /// Preset: Window Management (Space → W)
    public static var windowManagementPreset: SequenceDefinition {
        SequenceDefinition(
            id: UUID(uuidString: "5EEE0000-0000-0000-0000-000000000001")!,
            name: "Window Management",
            keys: ["space", "w"],
            action: .activateLayer(.custom("window")),
            description: "Activate window snapping layer"
        )
    }

    /// Preset: Navigation (Space → N)
    public static var navigationPreset: SequenceDefinition {
        SequenceDefinition(
            id: UUID(uuidString: "5EEE0000-0000-0000-0000-000000000003")!,
            name: "Navigation",
            keys: ["space", "n"],
            action: .activateLayer(.navigation),
            description: "Activate Vim navigation layer"
        )
    }

    /// Preset: App Launcher (Space → A)
    public static var appLauncherPreset: SequenceDefinition {
        SequenceDefinition(
            id: UUID(uuidString: "5EEE0000-0000-0000-0000-000000000002")!,
            name: "App Launcher",
            keys: ["space", "a"],
            action: .activateLayer(.custom("launcher")),
            description: "Activate app launcher layer"
        )
    }
}

// MARK: - SequenceAction

/// Action triggered by sequence completion
public enum SequenceAction: Codable, Equatable, Sendable {
    case activateLayer(RuleCollectionLayer)

    /// Human-readable action description
    public var displayName: String {
        switch self {
        case let .activateLayer(layer):
            String(localized: "Use \(layer.displayName) for one key")
        }
    }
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
