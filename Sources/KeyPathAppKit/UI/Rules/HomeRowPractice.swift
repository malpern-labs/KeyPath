import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// A stop is owned only while no later lifecycle request has superseded it.
@MainActor
struct HomeRowPause {
    var generation: () -> UInt64
    var running: () -> Bool
    var stopped: () -> Bool
    var pause: () async -> Bool
    var resume: () async -> Bool
    var keysUp: () -> Bool
    /// Hands remapping back when practice cannot turn it on itself.
    var giveUp: () -> Void = {}

    static func live(_ owner: ServiceLifecycleCoordinator) -> Self {
        Self(generation: { owner.sessionIntentGeneration }, running: {
            guard owner.sessionWantsRunning, !owner.startsSuppressed,
                  !owner.isRuntimeTransitionInProgress, !owner.isRecoveringFromSystemWake,
                  owner.sessionCleanupTask == nil, let report = owner.currentSessionReport()
            else { return false }
            return report.state == .running && report.tapActive
        }, stopped: {
            !owner.sessionWantsRunning && owner.sessionApplication == nil &&
                owner.sessionNonce == nil && owner.sessionCleanupTask == nil && !owner.startsSuppressed
        }, pause: { await owner.pauseForPractice() }, resume: {
            guard await owner.startKanata(reason: "Home row practice ended"),
                  let report = owner.currentSessionReport(), report.state == .running, report.tapActive else { return false }
            return await SystemStateProvider.shared.isEngineSocketResponding(path: report.controlSocketPath)
        }, keysUp: { SessionCapsRuntimeSupport.heldKeys().isEmpty }, giveUp: { owner.endPracticePause() })
    }
}

@MainActor
@Observable
final class HomeRowPractice {
    enum Phase: Equatable { case ready, pausing, typing, restoring, complete, interrupted, failed }
    /// Why practice stopped, so the sheet can say what to do about it.
    enum Interruption: Equatable { case stopped, notRunning, keysHeld, windowChanged, layout, idle, remappingChanged }

    private(set) var phase = Phase.ready
    private(set) var interruption = Interruption.stopped
    /// Finished exercises. Kept through an interruption so practice can continue.
    private(set) var trials: [HomeRowTrial] = []
    private(set) var current = HomeRowTrial(.jet)
    /// What went wrong in the last attempt; nil once a new attempt starts.
    private(set) var slip: HomeRowSlip?
    /// Counts slips, so the same mistake twice is announced twice.
    private(set) var slips = 0
    /// Changes with every key event, to restart the idle limit.
    private(set) var activity = 0
    private(set) var restoration: Task<Void, Never>?
    private var cancelled = false
    private var token: UInt64?
    private var pressed = Set<String>()
    private var lastEvent: TimeInterval = 0
    private let session: HomeRowPause
    private let restoreLimit: Duration
    private let prompts = HomeRowExercise.allCases + HomeRowExercise.allCases

    /// Keys typed this soon after a slip are the rest of the same attempt.
    private static let sameAttempt: TimeInterval = 0.7

    var retry: Bool {
        slip != nil
    }

    var total: Int {
        prompts.count
    }

    init(session: HomeRowPause, restoreLimit: Duration = .seconds(5)) {
        self.session = session
        self.restoreLimit = restoreLimit
    }

    /// Starts practice, or continues after an interruption at the same exercise.
    func start() async {
        guard phase == .ready || phase == .interrupted else { return }
        // Interrupted while remapping came back: every exercise is already done.
        guard trials.count < prompts.count else { phase = .complete; return }
        guard session.running() else { interrupt(.notRunning); return }
        guard session.keysUp() else { interrupt(.keysHeld); return }
        phase = .pausing
        cancelled = false
        slip = nil
        pressed.removeAll()
        current = HomeRowTrial(prompts[trials.count])
        let expected = session.generation() &+ 1
        let success = await session.pause()
        guard session.generation() == expected else { interrupt(.remappingChanged); return }
        token = expected
        guard session.stopped() else {
            if !cancelled { interruption = .remappingChanged }
            cancelled = true
            finish()
            return
        }
        phase = .typing
        if cancelled || !success { cancel(cancelled ? interruption : .remappingChanged) }
        else if !session.keysUp() { cancel(.keysHeld) }
    }

    func receive(_ key: String, down: Bool, time: TimeInterval, repeating: Bool = false) {
        guard phase == .typing else { return }
        guard token == session.generation(), session.stopped() else { cancel(.remappingChanged); return }
        activity &+= 1
        // A repeat is never a new press, whether or not its press was seen.
        if repeating { return }
        let gap = time - lastEvent
        lastEvent = time
        if down {
            let othersHeld = !pressed.isEmpty
            pressed.insert(key)
            if slip != nil {
                // Let the person finish the word they were typing. A new
                // attempt starts from the first key, with nothing else held.
                guard !othersHeld else { return }
                guard key == current.exercise.keys[0] else {
                    if gap >= Self.sameAttempt { slip = .wrongKey(got: key, expected: current.exercise.keys[0]) }
                    return
                }
                slip = nil
            }
        } else {
            // A release whose press was never seen says nothing about the attempt.
            guard pressed.remove(key) != nil, slip == nil else { return }
        }
        if let problem = current.attempt(key, down: down, time: time) {
            fail(problem)
            return
        }
        guard current.complete else { return }
        trials.append(current)
        if trials.count == prompts.count { finish() }
        else { current = HomeRowTrial(prompts[trials.count]) }
    }

    /// Real modifiers and Caps Lock spoil one attempt, not the whole practice.
    func receiveModifiers(capsLock: Bool, other: Bool) {
        guard phase == .typing else { return }
        guard token == session.generation(), session.stopped() else { cancel(.remappingChanged); return }
        activity &+= 1
        if capsLock { fail(.capsLock) }
        else if other { fail(.realModifier) }
        else if slip == .capsLock { slip = .startAgain }
    }

    private func fail(_ problem: HomeRowSlip) {
        current = HomeRowTrial(current.exercise)
        slip = problem
        slips += 1
    }

    func discard() {
        trials.removeAll()
        slip = nil
        current = HomeRowTrial(.jet)
    }

    func cancel(_ reason: Interruption = .stopped) {
        if phase == .ready { interrupt(reason) }
        if phase == .pausing || phase == .typing {
            if !cancelled { interruption = reason }
            cancelled = true
            slip = nil
            if phase == .typing { finish() }
        }
    }

    private func interrupt(_ reason: Interruption) {
        interruption = reason
        phase = .interrupted
    }

    private func finish() {
        guard let token else { return }
        self.token = nil
        phase = .restoring
        // This task must outlive dismissal and cancellation of the SwiftUI task.
        restoration = Task { @MainActor in
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: restoreLimit)
            while session.generation() == token, !session.stopped() || !session.keysUp(), clock.now < deadline {
                try? await clock.sleep(for: .milliseconds(40))
            }
            guard session.generation() == token else { interrupt(.remappingChanged); return }
            guard session.stopped(), session.keysUp() else {
                phase = .failed
                session.giveUp()
                return
            }
            guard await session.resume(), session.generation() == token &+ 1
            else { phase = .failed; return }
            phase = cancelled ? .interrupted : .complete
        }
    }
}

struct PracticeField: NSViewRepresentable {
    let practice: HomeRowPractice
    func makeNSView(context _: Context) -> Field {
        Field(practice: practice)
    }

    func updateNSView(_: Field, context _: Context) {}
    static func dismantleNSView(_ view: Field, coordinator _: ()) {
        view.practice.cancel()
    }

    @MainActor
    final class Field: NSView {
        let practice: HomeRowPractice
        private static let modifiers: NSEvent.ModifierFlags = [.control, .shift, .option, .command]
        private static let letters: [UInt16: String] = Dictionary(
            "abcdefghijklmnopqrstuvwxyz;".compactMap { letter in
                LogicalKeymap.keyCode(forQwertyLabel: String(letter)).map { (UInt16($0), String(letter)) }
            },
            uniquingKeysWith: { first, _ in first }
        )

        init(practice: HomeRowPractice) {
            self.practice = practice
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(String(localized: "Home row practice area"))
        }

        required init?(coder _: NSCoder) {
            nil
        }

        override var acceptsFirstResponder: Bool {
            true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { practice.cancel(); return }
            NotificationCenter.default.addObserver(self, selector: #selector(stop(_:)), name: NSWindow.didResignKeyNotification, object: window)
            Task { @MainActor [weak self] in
                guard let self, practice.phase == .typing else { return }
                guard let window = self.window, window.isKeyWindow, NSApp.isActive,
                      window.makeFirstResponder(self), window.firstResponder === self
                else { practice.cancel(.windowChanged); return }
                if NSEvent.modifierFlags.contains(.capsLock) { practice.receiveModifiers(capsLock: true, other: false) }
            }
        }

        @objc private func stop(_: Notification) {
            practice.cancel(.windowChanged)
        }

        override func resignFirstResponder() -> Bool {
            practice.cancel(.windowChanged); return true
        }

        override func keyDown(with event: NSEvent) {
            record(event, down: true)
        }

        override func keyUp(with event: NSEvent) {
            record(event, down: false)
        }

        override func flagsChanged(with event: NSEvent) {
            practice.receiveModifiers(
                capsLock: event.modifierFlags.contains(.capsLock),
                other: !event.modifierFlags.isDisjoint(with: Self.modifiers)
            )
        }

        /// Usually flagsChanged said so already, but a key can also arrive with
        /// its modifier attached. Never ignore it silently.
        func reportModifiedKey(_ event: NSEvent) {
            guard practice.slip != .realModifier, practice.slip != .capsLock else { return }
            flagsChanged(with: event)
        }

        private func record(_ event: NSEvent, down: Bool) {
            guard NSApp.isActive, window?.isKeyWindow == true, window?.firstResponder === self
            else { practice.cancel(.windowChanged); return }
            guard event.keyCode != 53 else { practice.cancel(); return }
            if down {
                guard event.modifierFlags.isDisjoint(with: Self.modifiers.union(.capsLock)) else {
                    reportModifiedKey(event)
                    return
                }
                let expected = practice.current.exercise.keys.first { LogicalKeymap.keyCode(forQwertyLabel: $0) == event.keyCode }
                if let expected, event.charactersIgnoringModifiers != expected { practice.cancel(.layout); return }
            }
            // An unnamed key only ever marks a slip; it is never recorded.
            let key = Self.letters[event.keyCode] ?? "key-\(event.keyCode)"
            practice.receive(key, down: down, time: event.timestamp, repeating: down && event.isARepeat)
        }
    }
}
