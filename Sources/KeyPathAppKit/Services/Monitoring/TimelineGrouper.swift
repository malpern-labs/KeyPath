import Foundation
import KeyPathRulesCore

// MARK: - Segment Types

enum TimelineSegment: Identifiable {
    case textRun(TextRunSegment)
    case eventCard(EventCardSegment)
    case layerDivider(LayerDividerSegment)
    case appChanged(AppChangedSegment)

    var id: UUID {
        switch self {
        case let .textRun(s): s.id
        case let .eventCard(s): s.id
        case let .layerDivider(s): s.id
        case let .appChanged(s): s.id
        }
    }

    var timestamp: Date {
        switch self {
        case let .textRun(s): s.characters.first?.timestamp ?? Date()
        case let .eventCard(s): s.timestamp
        case let .layerDivider(s): s.timestamp
        case let .appChanged(s): s.timestamp
        }
    }
}

struct TextRunSegment: Identifiable {
    let id = UUID()
    let characters: [TextRunCharacter]
}

struct TextRunCharacter: Identifiable {
    let id: UUID
    let displayChar: String
    let rawKey: String
    let timestamp: Date
    let layer: String?
    let kanataTimestamp: UInt64?
}

struct EventCardSegment: Identifiable {
    let id: UUID
    let timestamp: Date
    let cardKind: EventCardKind
}

enum EventCardKind {
    case tapHold(TapHoldCardData)
    case hrmDecision(HrmCardData)
    case oneShot(OneShotPayload)
    case chord(ChordPayload)
    case tapDance(TapDancePayload)
    case nonPrintableKeys(keys: [(key: String, count: Int)])
    case actionDispatched(ActionDispatchedPayload)
}

struct TapHoldCardData {
    let key: String
    let outputAction: String
    let reason: String?
    let isHold: Bool
}

struct HrmCardData {
    let key: String
    let decision: KanataHrmDecision
    let reason: KanataHrmDecisionReason
    let decideLatencyMs: Int?
    let configuredThresholdMs: Int?
    let isNearThreshold: Bool
    let nextKey: String?
}

struct LayerDividerSegment: Identifiable {
    let id = UUID()
    let timestamp: Date
    let layerName: String
}

struct AppChangedSegment: Identifiable {
    let id = UUID()
    let timestamp: Date
    let appName: String
    let bundleIdentifier: String
}

// MARK: - Grouper

enum TimelineGrouper {
    /// A key that types nothing, as the history shows it.
    static func symbol(for key: String) -> String {
        guard let known = KeyNames.key(key) else { return key }
        return known.menuSymbol ?? known.kanata.uppercased()
    }

    /// What a key adds to a run of text.
    static func character(for key: String) -> String? {
        guard let known = KeyNames.key(key) else { return nil }
        return switch known.kanata {
        case "spc": " "
        case "tab": "⇥"
        default: known.character
        }
    }

    private static func removeTrailingKeyInput(_ key: String, from textRun: inout [TextRunCharacter]) {
        if let lastIdx = textRun.indices.last,
           textRun[lastIdx].rawKey.lowercased() == key.lowercased()
        {
            textRun.remove(at: lastIdx)
        }
    }

    static func group(_ events: [KeystrokeTimelineEvent], currentLayer _: String) -> [TimelineSegment] {
        var segments: [TimelineSegment] = []
        var currentTextRun: [TextRunCharacter] = []

        func flushTextRun() {
            guard !currentTextRun.isEmpty else { return }
            segments.append(.textRun(TextRunSegment(characters: currentTextRun)))
            currentTextRun = []
        }

        func appendNonPrintable(key: String, id: UUID, timestamp: Date) {
            if let last = segments.last,
               case let .eventCard(card) = last,
               case var .nonPrintableKeys(keys) = card.cardKind
            {
                if let lastIdx = keys.indices.last, keys[lastIdx].key == key {
                    keys[lastIdx].count += 1
                } else {
                    keys.append((key: key, count: 1))
                }
                segments[segments.count - 1] = .eventCard(EventCardSegment(
                    id: card.id,
                    timestamp: card.timestamp,
                    cardKind: .nonPrintableKeys(keys: keys)
                ))
            } else {
                segments.append(.eventCard(EventCardSegment(
                    id: id,
                    timestamp: timestamp,
                    cardKind: .nonPrintableKeys(keys: [(key: key, count: 1)])
                )))
            }
        }

        for event in events {
            switch event.kind {
            case let .keyInput(payload):
                guard payload.action == .press else { continue }

                if KeyNames.key(payload.key)?.isModifier == true {
                    continue
                }

                if let displayChar = character(for: payload.key) {
                    currentTextRun.append(TextRunCharacter(
                        id: event.id,
                        displayChar: displayChar,
                        rawKey: payload.key,
                        timestamp: event.timestamp,
                        layer: payload.layer,
                        kanataTimestamp: payload.kanataTimestamp
                    ))
                } else {
                    flushTextRun()
                    appendNonPrintable(key: payload.key, id: event.id, timestamp: event.timestamp)
                }

            case let .layerChanged(payload):
                flushTextRun()
                segments.append(.layerDivider(LayerDividerSegment(
                    timestamp: event.timestamp,
                    layerName: payload.layerName
                )))

            case let .tapActivated(payload):
                let tapOutput = payload.outputAction.isEmpty ? payload.key : payload.outputAction
                if let displayChar = character(for: tapOutput) {
                    removeTrailingKeyInput(payload.key, from: &currentTextRun)
                    currentTextRun.append(TextRunCharacter(
                        id: event.id,
                        displayChar: displayChar,
                        rawKey: payload.key,
                        timestamp: event.timestamp,
                        layer: nil,
                        kanataTimestamp: payload.kanataTimestamp
                    ))
                } else {
                    removeTrailingKeyInput(payload.key, from: &currentTextRun)
                    flushTextRun()
                    segments.append(.eventCard(EventCardSegment(
                        id: event.id,
                        timestamp: event.timestamp,
                        cardKind: .tapHold(TapHoldCardData(
                            key: payload.key,
                            outputAction: payload.outputAction,
                            reason: payload.reason,
                            isHold: false
                        ))
                    )))
                }

            case let .holdActivated(payload):
                removeTrailingKeyInput(payload.key, from: &currentTextRun)
                flushTextRun()
                segments.append(.eventCard(EventCardSegment(
                    id: event.id,
                    timestamp: event.timestamp,
                    cardKind: .tapHold(TapHoldCardData(
                        key: payload.key,
                        outputAction: payload.outputAction,
                        reason: payload.reason,
                        isHold: true
                    ))
                )))

            case let .hrmDecision(payload):
                removeTrailingKeyInput(payload.key, from: &currentTextRun)
                flushTextRun()
                segments.append(.eventCard(EventCardSegment(
                    id: event.id,
                    timestamp: event.timestamp,
                    cardKind: .hrmDecision(HrmCardData(
                        key: payload.key,
                        decision: payload.decision,
                        reason: payload.reason,
                        decideLatencyMs: payload.decideLatencyMs,
                        configuredThresholdMs: payload.configuredThresholdMs,
                        isNearThreshold: payload.isNearThreshold,
                        nextKey: payload.nextKey
                    ))
                )))

            case let .oneShotActivated(payload):
                flushTextRun()
                segments.append(.eventCard(EventCardSegment(
                    id: event.id,
                    timestamp: event.timestamp,
                    cardKind: .oneShot(payload)
                )))

            case let .chordResolved(payload):
                flushTextRun()
                segments.append(.eventCard(EventCardSegment(
                    id: event.id,
                    timestamp: event.timestamp,
                    cardKind: .chord(payload)
                )))

            case let .tapDanceResolved(payload):
                flushTextRun()
                segments.append(.eventCard(EventCardSegment(
                    id: event.id,
                    timestamp: event.timestamp,
                    cardKind: .tapDance(payload)
                )))

            case let .appChanged(payload):
                flushTextRun()
                segments.append(.appChanged(AppChangedSegment(
                    timestamp: event.timestamp,
                    appName: payload.appName,
                    bundleIdentifier: payload.bundleIdentifier
                )))

            case let .actionDispatched(payload):
                flushTextRun()
                segments.append(.eventCard(EventCardSegment(
                    id: event.id,
                    timestamp: event.timestamp,
                    cardKind: .actionDispatched(payload)
                )))
            }
        }

        flushTextRun()
        return segments
    }
}
