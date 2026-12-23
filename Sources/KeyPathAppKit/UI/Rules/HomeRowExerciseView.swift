import AppKit
import SwiftUI

/// Words for the practice: what to do now, and what to do after a slip.
/// Pure, so every message can be tested without a window.
enum HomeRowGuidance {
    static func title(_ exercise: HomeRowExercise) -> String {
        switch exercise {
        case .jet: String(localized: "Type jet")
        case .air: String(localized: "Type air")
        case .copy: String(localized: "Hold J and tap C")
        case .capital: String(localized: "Hold A and tap I")
        case .mixed: String(localized: "Type iPhone")
        }
    }

    static func detail(_ exercise: HomeRowExercise) -> String {
        switch exercise {
        case .jet, .air: String(localized: "Type it the way you normally would.")
        case .copy: String(localized: "J is your Command key, so this is Copy.")
        case .capital: String(localized: "A is your Shift key, so this is a capital I.")
        case .mixed: String(localized: "For the capital P, hold A and tap P. Let go of A before you type h.")
        }
    }

    /// The one thing to do now.
    static func next(_ trial: HomeRowTrial) -> String {
        let exercise = trial.exercise
        guard let expected = trial.expected else {
            return String(localized: "Let go of all keys")
        }
        let key = expected.uppercased()
        if exercise.isChord {
            let hold = exercise.keys[exercise.chordIndex]
            if trial.count == exercise.chordIndex { return String(localized: "Press \(key) and keep holding it") }
            if trial.count == exercise.chordIndex + 1 {
                return String(localized: "Keep holding \(hold.uppercased()) and tap \(key)")
            }
            if trial.count == exercise.chordIndex + 2, trial.held.contains(hold) {
                return String(localized: "Let go of \(hold.uppercased()), then type \(key)")
            }
        }
        return trial.count == 0 ? String(localized: "Start with \(key)") : String(localized: "Now \(key)")
    }

    /// What happened in the last attempt.
    static func problem(_ slip: HomeRowSlip) -> String {
        switch slip {
        case let .wrongKey(got, expected):
            if let got = name(got) {
                String(localized: "You pressed \(got). The next key was \(expected.uppercased()).")
            } else {
                String(localized: "That was a different key. The next key was \(expected.uppercased()).")
            }
        case let .extraKey(key):
            if let key = name(key) {
                String(localized: "You pressed \(key) after the exercise was finished.")
            } else {
                String(localized: "You pressed another key after the exercise was finished.")
            }
        case let .letGoEarly(hold, tap):
            String(localized: "You let go of \(hold.uppercased()) too soon. Keep it down while you tap \(tap.uppercased()).")
        case let .heldTooLong(hold, next):
            String(localized: "\(hold.uppercased()) was still down. Let go of it before you type \(next.uppercased()).")
        case .tooSlow: String(localized: "That took a while. Try it again in one go.")
        case .realModifier: String(localized: "Use only the keys shown, not Shift or Command.")
        case .capsLock: String(localized: "Caps Lock is on. Press it once to turn it off.")
        case .startAgain: String(localized: "That didn’t come through cleanly.")
        }
    }

    static func recovery(_ slip: HomeRowSlip, exercise: HomeRowExercise) -> String {
        let first = exercise.keys[0].uppercased()
        return switch slip {
        case .capsLock: String(localized: "Then start again with \(first).")
        default: String(localized: "Let go of all keys, then start again with \(first).")
        }
    }

    static func interruption(_ reason: HomeRowPractice.Interruption) -> String {
        switch reason {
        case .stopped: String(localized: "You stopped practice.")
        case .notRunning: String(localized: "Remapping is off. Open Status and start it, then continue.")
        case .keysHeld: String(localized: "A key was still down. Let go of all keys, then continue.")
        case .windowChanged: String(localized: "Practice stopped because you switched to another window.")
        case .layout: String(localized: "Your Mac isn’t using a US QWERTY layout. Switch the input source to U.S., then continue.")
        case .idle: String(localized: "Practice stopped because nothing was typed for a while.")
        case .remappingChanged: String(localized: "Practice stopped because remapping changed. Check that it is running, then continue.")
        }
    }

    /// Letters are named; anything else is described, not shown.
    private static func name(_ key: String) -> String? {
        key.count == 1 ? key.uppercased() : nil
    }
}

/// One exercise: the keys in order, the next one lit, and one line saying what
/// to do now. After a slip that line says what happened and how to restart.
struct HomeRowExerciseView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let trial: HomeRowTrial
    let slip: HomeRowSlip?
    var slips = 0
    let finished: Int
    let total: Int

    var body: some View {
        VStack(spacing: 18) {
            progress
            VStack(spacing: 4) {
                Text(HomeRowGuidance.title(trial.exercise)).font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(HomeRowGuidance.detail(trial.exercise)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(trial.exercise.keys.enumerated()), id: \.offset) { index, key in
                    keycap(key, index: index)
                }
            }
            .accessibilityHidden(true)
            guidance
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: trial.count)
        .onChange(of: slips) { _, _ in
            guard let slip else { return }
            announce(HomeRowGuidance.problem(slip) + " " + HomeRowGuidance.recovery(slip, exercise: trial.exercise))
        }
        .onChange(of: finished) { _, _ in
            announce(HomeRowGuidance.title(trial.exercise) + ". " + HomeRowGuidance.detail(trial.exercise))
        }
    }

    private func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(0 ..< total, id: \.self) { index in
                Capsule()
                    .fill(index < finished ? Color.green : index == finished ? Color.accentColor : Color.primary.opacity(0.12))
                    .frame(height: 4)
            }
            Text("\(finished + 1) of \(total)").font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                .padding(.leading, 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Exercise \(finished + 1) of \(total)"))
    }

    private func keycap(_ key: String, index: Int) -> some View {
        let isHold = trial.exercise.isChord && index == trial.exercise.chordIndex
        let isTap = trial.exercise.isChord && index == trial.exercise.chordIndex + 1
        let done = index < trial.count
        let isDown = done && trial.held.contains(key)
        let isNext = index == trial.count
        let letGo = isHold && isDown && trial.count > index + 1
        let tint: Color = done ? .green : isNext ? .accentColor : .secondary
        return VStack(spacing: 5) {
            Text(key.uppercased())
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(done || isNext ? .primary : .secondary)
                .frame(width: 46, height: 46)
                .background(RoundedRectangle(cornerRadius: 9).fill(tint.opacity(isDown ? 0.35 : done || isNext ? 0.16 : 0.06)))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(tint.opacity(isNext ? 1 : 0.35), lineWidth: isNext ? 2.5 : 1))
                .overlay(alignment: .topTrailing) {
                    if done, !isDown {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 13))
                            .foregroundStyle(.white, .green).offset(x: 5, y: -5)
                    }
                }
            Text(isHold ? (letGo ? String(localized: "let go") : String(localized: "hold")) : isTap ? String(localized: "tap") : " ")
                .font(.caption.weight(letGo ? .bold : .regular)).foregroundStyle(letGo ? .primary : .secondary)
                .fixedSize()
        }
    }

    /// Fixed height, so nothing jumps when a slip appears.
    private var guidance: some View {
        VStack(spacing: 4) {
            if let slip {
                Label {
                    Text(HomeRowGuidance.problem(slip))
                } icon: {
                    Image(systemName: "arrow.counterclockwise").foregroundStyle(.orange)
                }
                .font(.headline)
                Text(HomeRowGuidance.recovery(slip, exercise: trial.exercise))
                Text("Retries don’t count against you.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(HomeRowGuidance.next(trial)).font(.headline)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 86)
        .background(RoundedRectangle(cornerRadius: 10).fill(slip == nil ? Color.primary.opacity(0.04) : Color.orange.opacity(0.12)))
        .accessibilityIdentifier("hrm-tune-guidance")
    }
}
