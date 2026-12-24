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

    /// What the exercise should produce, piece by piece, and the keys that make
    /// each piece. In iPhone, A and P together make the capital P.
    static func pieces(_ exercise: HomeRowExercise) -> [(text: String, keys: ClosedRange<Int>)] {
        switch exercise {
        case .jet: [("j", 0 ... 0), ("e", 1 ... 1), ("t", 2 ... 2)]
        case .air: [("a", 0 ... 0), ("i", 1 ... 1), ("r", 2 ... 2)]
        case .copy: [("⌘", 0 ... 0), ("C", 1 ... 1)]
        case .capital: [("⇧", 0 ... 0), ("I", 1 ... 1)]
        case .mixed: [("i", 0 ... 0), ("P", 1 ... 2), ("h", 3 ... 3), ("o", 4 ... 4), ("n", 5 ... 5), ("e", 6 ... 6)]
        }
    }

    static func detail(_ exercise: HomeRowExercise) -> String {
        switch exercise {
        case .jet, .air: String(localized: "Type it the way you normally would.")
        case .copy: String(localized: "Copy: hold J and tap C.")
        case .capital: String(localized: "A capital I: hold A and tap I.")
        case .mixed: String(localized: "For the capital P, hold A and tap P.")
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

    /// What would have come out right, only where it differs.
    static func outcome(_ now: HomeRowScore, _ next: HomeRowScore?) -> String {
        guard let next else {
            return String(localized: "No other setting did clearly better with what you typed.")
        }
        var lines: [String] = []
        let caught = 6 - next.missed - next.capitals
        let before = 6 - now.missed - now.capitals
        if caught != before {
            lines.append(String(localized: "\(caught) of 6 shortcuts and capitals would work, instead of \(before)."))
        }
        if next.accidents != now.accidents {
            lines.append(String(localized: "\(4 - next.accidents) of 4 words would come out clean, instead of \(4 - now.accidents)."))
        }
        if next.delay != now.delay {
            lines.append(next.delay < now.delay
                ? String(localized: "Letters would appear \(now.delay - next.delay) ms sooner.")
                : String(localized: "Letters would appear \(next.delay - now.delay) ms later."))
        }
        return lines.joined(separator: "\n")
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

/// One exercise: the word, filling in as the keys land, and a single line under
/// it. The line says what to do now, or what went wrong and how to restart.
struct HomeRowExerciseView: View {
    let trial: HomeRowTrial
    let slip: HomeRowSlip?
    var slips = 0
    let finished: Int
    let total: Int

    var body: some View {
        VStack(spacing: 10) {
            word
            VStack(spacing: 3) {
                Text(slip.map(HomeRowGuidance.problem) ?? line)
                    .foregroundStyle(slip == nil ? Color.primary : Color.orange)
                Text(slip.map { HomeRowGuidance.recovery($0, exercise: trial.exercise) } ?? " ")
                    .foregroundStyle(.secondary)
            }
            .font(.title3)
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hrm-tune-guidance")
        }
        .onChange(of: slips) { _, _ in
            guard let slip else { return }
            announce(HomeRowGuidance.problem(slip) + " " + HomeRowGuidance.recovery(slip, exercise: trial.exercise))
        }
        .onChange(of: finished) { _, _ in
            announce(HomeRowGuidance.title(trial.exercise) + ". " + HomeRowGuidance.detail(trial.exercise))
        }
    }

    /// Explains a shortcut before it starts, then follows the fingers.
    private var line: String {
        trial.count == 0 ? HomeRowGuidance.detail(trial.exercise) : HomeRowGuidance.next(trial)
    }

    private func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    private var word: some View {
        HStack(spacing: 4) {
            ForEach(Array(HomeRowGuidance.pieces(trial.exercise).enumerated()), id: \.offset) { _, piece in
                let done = trial.count > piece.keys.upperBound
                let next = piece.keys.contains(trial.count)
                Text(verbatim: piece.text)
                    .foregroundStyle(done ? Color.primary : next ? Color.accentColor : Color.primary.opacity(0.22))
            }
        }
        .font(.system(size: 76, weight: .semibold, design: .rounded))
        .frame(height: 88)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(HomeRowGuidance.title(trial.exercise))
        .accessibilityAddTraits(.isHeader)
    }
}

/// Ten quiet dots, one per exercise.
struct HomeRowPracticeProgress: View {
    let finished: Int
    let total: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0 ..< total, id: \.self) { index in
                Circle()
                    .fill(index == finished ? Color.accentColor : Color.primary.opacity(index < finished ? 0.7 : 0.18))
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Exercise \(finished + 1) of \(total)"))
    }
}
