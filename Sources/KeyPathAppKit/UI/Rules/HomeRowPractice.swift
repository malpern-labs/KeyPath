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
        }, pause: { await owner.stopKanata(reason: "Home row practice") }, resume: {
            guard await owner.startKanata(reason: "Home row practice ended"),
                  let report = owner.currentSessionReport(), report.state == .running, report.tapActive else { return false }
            return await SystemStateProvider.shared.isEngineSocketResponding(path: report.controlSocketPath)
        }, keysUp: { SessionCapsRuntimeSupport.heldKeys().isEmpty })
    }
}

@MainActor
@Observable
final class HomeRowPractice {
    enum Phase: Equatable { case ready, pausing, typing, restoring, complete, interrupted, failed }
    private(set) var phase = Phase.ready
    private(set) var trials: [HomeRowTrial] = []
    private(set) var current = HomeRowTrial(.jet)
    private(set) var retry = false
    private(set) var restoration: Task<Void, Never>?
    private var cancelled = false
    private var token: UInt64?
    private let session: HomeRowPause
    private let prompts = HomeRowExercise.allCases + HomeRowExercise.allCases

    init(session: HomeRowPause) {
        self.session = session
    }

    func start() async {
        guard phase == .ready else { return }
        guard session.running(), session.keysUp() else { phase = .interrupted; return }
        phase = .pausing
        let expected = session.generation() &+ 1
        let success = await session.pause()
        guard session.generation() == expected else { phase = .interrupted; return }
        token = expected
        guard session.stopped() else {
            cancelled = true
            finish()
            return
        }
        phase = .typing
        if cancelled || !success || !session.keysUp() { cancel() }
    }

    func receive(_ key: String, down: Bool, time: TimeInterval, repeating: Bool = false) {
        guard phase == .typing else { return }
        guard token == session.generation(), session.stopped() else { cancel(); return }
        if retry, repeating { return }
        if repeating {
            if !down || !current.held.contains(key) { cancel() }
            return
        }
        if retry {
            guard down else { return }
            retry = false
        }
        guard current.accept(key, down: down, time: time) else {
            current = HomeRowTrial(current.exercise)
            retry = true
            return
        }
        guard current.complete else { return }
        trials.append(current)
        if trials.count == prompts.count { finish() }
        else { current = HomeRowTrial(prompts[trials.count]) }
    }

    func discard() {
        trials.removeAll()
        current = HomeRowTrial(.jet)
    }

    func cancel() {
        if phase == .ready { phase = .interrupted }
        if phase == .pausing || phase == .typing {
            cancelled = true
            discard()
            if phase == .typing { finish() }
        }
    }

    private func finish() {
        guard let token else { return }
        self.token = nil
        phase = .restoring
        // This task must outlive dismissal and cancellation of the SwiftUI task.
        restoration = Task { @MainActor in
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            while session.generation() == token, !session.stopped() || !session.keysUp(), clock.now < deadline {
                try? await clock.sleep(for: .milliseconds(40))
            }
            guard session.generation() == token else { phase = .interrupted; return }
            guard session.stopped(), session.keysUp(),
                  await session.resume(), session.generation() == token &+ 1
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
                      window.makeFirstResponder(self), window.firstResponder === self else { practice.cancel(); return }
            }
        }

        @objc private func stop(_: Notification) {
            practice.cancel()
        }

        override func resignFirstResponder() -> Bool {
            practice.cancel(); return true
        }

        override func keyDown(with event: NSEvent) {
            record(event, down: true)
        }

        override func keyUp(with event: NSEvent) {
            record(event, down: false)
        }

        override func flagsChanged(with _: NSEvent) {
            practice.cancel()
        }

        private func record(_ event: NSEvent, down: Bool) {
            guard NSApp.isActive, window?.isKeyWindow == true, window?.firstResponder === self,
                  event.modifierFlags.intersection([.control, .shift, .option, .command, .capsLock]).isEmpty,
                  event.keyCode != 53 else { practice.cancel(); return }
            let key = practice.current.exercise.keys.first { LogicalKeymap.keyCode(forQwertyLabel: $0) == event.keyCode }
            if down, let key, event.charactersIgnoringModifiers != key { practice.cancel(); return }
            practice.receive(key ?? "", down: down, time: event.timestamp, repeating: down && event.isARepeat)
        }
    }
}
