import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// The tour's lit keyboard, used as the practice surface: the home row before
/// practice, then the next key, the key to hold and the keys that are down.
struct HomeRowPracticeStage: View {
    enum Mode: Equatable {
        case homeRow
        /// Only F and J, where the index fingers rest.
        case hands
        case exercise(HomeRowExercise, count: Int, held: Set<String>)
        case resting
    }

    static let width: CGFloat = 760
    @MainActor static var height: CGFloat {
        let frame = KeyboardStageSceneBuilder.practiceFrame
        return (width * CGFloat(frame.size.height / frame.size.width)).rounded()
    }

    /// Fades the far rows into the sheet.
    static let fade = Gradient(stops: [
        .init(color: .clear, location: 0), .init(color: .black.opacity(0.35), location: 0.16),
        .init(color: .black, location: 0.34),
    ])

    let mode: Mode
    var renderer = KeyboardStageRendererPreference.automatic
    /// The tour's slow reveal would delay a one-minute exercise.
    @State private var entrance = KeyboardStageEntranceController(settled: true)

    var body: some View {
        KeyboardStageHost(
            scene: Self.scene(mode),
            interaction: Self.interaction(mode),
            renderer: renderer,
            entrance: entrance
        )
        .frame(width: Self.width, height: Self.height)
        .mask(LinearGradient(gradient: Self.fade, startPoint: .top, endPoint: .bottom))
        // The practice field must keep keyboard focus, and the words below
        // already say everything the picture shows.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func scene(_ mode: Mode, displayMode: KeyboardStageDisplayMode = .standard) -> KeyboardStageScene {
        KeyboardStageSceneBuilder.makePractice(highlights: highlights(mode), displayMode: displayMode)
    }

    static func highlights(_ mode: Mode) -> [UInt16: KeyboardStageSceneBuilder.PracticeKey] {
        switch mode {
        case .resting:
            return [:]
        case .hands:
            return keyed(["f", "j"].reduce(into: [:]) { $0[$1] = .init(role: .next, glow: 0.9, light: 0.8) })
        case .homeRow:
            let symbols = ["a": "⇧", "s": "⌃", "d": "⌥", "f": "⌘", "j": "⌘", "k": "⌥", "l": "⌃", ";": "⇧"]
            return keyed(symbols.mapValues { .init(role: .next, glow: 0.5, light: 0.45, note: $0) })
        case let .exercise(exercise, count, held):
            var keys: [String: KeyboardStageSceneBuilder.PracticeKey] = [:]
            for (index, key) in exercise.keys.enumerated() {
                let isHold = exercise.isChord && index == exercise.chordIndex
                let isTap = exercise.isChord && index == exercise.chordIndex + 1
                let letGo = isHold && held.contains(key) && count > index + 1
                let note: String? = letGo ? String(localized: "let go") : isHold ? String(localized: "hold") : isTap ? String(localized: "tap") : nil
                keys[key] = index < count ? .init(role: .done, glow: 0.3, light: 0.25, note: note)
                    : index == count ? .init(role: .next, glow: 1, light: 1, note: note)
                    : .init(role: .standard, glow: 0, note: note)
            }
            return keyed(keys)
        }
    }

    static func interaction(_ mode: Mode) -> KeyboardStageInteractionState {
        guard case let .exercise(_, count, held) = mode else { return .idle }
        let codes = Set(held.compactMap { LogicalKeymap.keyCode(forQwertyLabel: $0) })
        return KeyboardStageInteractionState(
            pressedKeyCodes: codes, heldKeyCodes: codes,
            phase: codes.isEmpty ? .release : .press, revision: UInt64(count * 2 + codes.count)
        )
    }

    private static func keyed(
        _ keys: [String: KeyboardStageSceneBuilder.PracticeKey]
    ) -> [UInt16: KeyboardStageSceneBuilder.PracticeKey] {
        Dictionary(uniqueKeysWithValues: keys.compactMap { key, value in
            LogicalKeymap.keyCode(forQwertyLabel: key).map { ($0, value) }
        })
    }
}
