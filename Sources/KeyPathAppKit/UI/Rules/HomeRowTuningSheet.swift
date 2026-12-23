import KeyPathCore
import KeyPathRulesCore
import SwiftUI

struct HomeRowTuningButton: View {
    @Environment(KanataViewModel.self) private var manager
    @AppStorage(KeymapPreferences.keymapIdKey) private var layout = LogicalKeymap.defaultId
    @State private var showing = false
    let config: HomeRowModsConfig
    let save: (HomeRowModsConfig, HomeRowModsConfig) async -> Void

    var body: some View {
        Button("Tune Typing…") { showing = true }
            .accessibilityIdentifier("hrm-tune")
            .disabled(layout != LogicalKeymap.defaultId || !HomeRowReplay.supports(config))
            .help("Use QWERTY with A as Shift, J as Command, opposite-hand detection and shared timing.")
            .sheet(isPresented: $showing) {
                HomeRowTuningSheet(original: config, session: .live(manager.underlyingManager.serviceLifecycleCoordinator)) { expected, next in
                    guard layout == LogicalKeymap.defaultId, installed == expected else { return false }
                    await save(expected, next)
                    return installed == next
                }
            }
    }

    private var installed: HomeRowModsConfig? {
        manager.ruleCollections.first { $0.id == RuleCollectionIdentifier.homeRowMods && $0.isEnabled }?.configuration.homeRowModsConfig
    }
}

private struct HomeRowTuningSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var practice: HomeRowPractice
    @State private var goal = HomeRowGoal.balance
    @State private var baseline: HomeRowComparison?
    @State private var suggestion: HomeRowComparison?
    @State private var failed = false
    @State private var saving = false
    @State private var applied = false
    @State private var original: HomeRowModsConfig
    let session: HomeRowPause
    let save: (HomeRowModsConfig, HomeRowModsConfig) async -> Bool

    init(original: HomeRowModsConfig, session: HomeRowPause, save: @escaping (HomeRowModsConfig, HomeRowModsConfig) async -> Bool) {
        _original = State(initialValue: original)
        _practice = State(initialValue: HomeRowPractice(session: session))
        self.session = session
        self.save = save
    }

    private var busy: Bool {
        [.pausing, .typing, .restoring].contains(practice.phase) || saving
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tune Home Row Mods").font(.title2.bold())
            switch practice.phase {
            case .ready:
                Picker("What would you like to improve?", selection: $goal) {
                    Text("Overall balance").tag(HomeRowGoal.balance)
                    Text("Accidental shortcuts").tag(HomeRowGoal.accidents)
                    Text("Missed shortcuts").tag(HomeRowGoal.shortcuts)
                    Text("Capital letters").tag(HomeRowGoal.capitals)
                    Text("Delayed letters").tag(HomeRowGoal.delay)
                }.accessibilityIdentifier("hrm-tune-goal")
                Text("You’ll do ten short exercises, about a minute in all: type a word, or hold one key and tap another. The next key is always lit, and you can retry as often as you like.")
                Text(
                    "Remapping is paused while you practice, so nothing you type goes to other apps. Use a US QWERTY keyboard with Caps Lock off. Practice timings stay on this Mac, and only Home Row Mods is compared."
                )
                .foregroundStyle(.secondary)
            case .pausing: ProgressView("Pausing remapping…")
            case .typing: exercise
            case .restoring: ProgressView("Release all keys to resume remapping…")
            case .failed: Text("KeyPath couldn’t confirm remapping is running. Release all keys, then open Status and start remapping if it’s off.")
            case .interrupted:
                Text(HomeRowGuidance.interruption(practice.interruption)).font(.headline)
                if !practice.trials.isEmpty {
                    Text("You finished \(practice.trials.count) of \(practice.total) exercises. Continue picks up at the next one.").foregroundStyle(.secondary)
                }
            case .complete:
                if failed {
                    Text("KeyPath couldn’t verify the comparison or settings. Check Home Row Mods before trying again.")
                } else if let baseline {
                    comparison(baseline, title: "Before")
                    if let suggestion {
                        comparison(suggestion, title: applied ? "Applied" : "Suggested")
                        Text("On Press decides when the other key goes down. On Release waits for it to come up. The timing window applies to all home row modifiers.")
                    } else {
                        Text("These exercises didn’t show a clear improvement. Keep your current settings.")
                    }
                    Text("Delay measures the first output for jet and air. Results are estimates for this practice session.").foregroundStyle(.secondary)
                } else {
                    ProgressView("Comparing timing settings…").task {
                        do {
                            let result = try await HomeRowReplay.compare(original, trials: practice.trials, goal: goal)
                            try Task.checkCancellation()
                            suggestion = result.1
                            baseline = result.0
                        } catch { failed = true }
                        practice.discard()
                    }
                }
            }
            Divider()
            HStack {
                Spacer()
                if busy {
                    if practice.phase != .restoring, !saving {
                        Button("Stop Practice") { practice.cancel() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("hrm-tune-stop")
                    }
                } else {
                    Button(applied ? "Done" : "Close") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("hrm-tune-close")
                    if practice.phase == .ready {
                        Button("Start Practice") { Task { await practice.start() } }.accessibilityIdentifier("hrm-tune-start")
                    } else if practice.phase == .interrupted {
                        if !practice.trials.isEmpty {
                            Button("Start Over") { practice = HomeRowPractice(session: session) }.accessibilityIdentifier("hrm-tune-start-over")
                        }
                        Button("Continue Practice") { Task { await practice.start() } }.accessibilityIdentifier("hrm-tune-continue")
                    } else if !applied, baseline != nil, !failed {
                        Button("Try Again") {
                            baseline = nil
                            suggestion = nil
                            practice = HomeRowPractice(session: session)
                        }.accessibilityIdentifier("hrm-tune-retry")
                    }
                    if let suggestion, !failed {
                        Button(applied ? "Undo" : "Apply") {
                            saving = true
                            Task {
                                let ok = await save(applied ? suggestion.config : original, applied ? original : suggestion.config)
                                saving = false
                                if ok { applied.toggle() } else { failed = true }
                            }
                        }.accessibilityIdentifier("hrm-tune-apply")
                    }
                }
            }
        }
        .padding(24).frame(width: 520, alignment: .leading)
        .interactiveDismissDisabled(busy)
        .onDisappear { practice.cancel() }
    }

    private var exercise: some View {
        VStack(spacing: 14) {
            HomeRowExerciseView(trial: practice.current, slip: practice.slip, slips: practice.slips, finished: practice.trials.count, total: practice.total)
            Text("Remapping is paused, so no letters appear. Press Escape to stop.").font(.caption).foregroundStyle(.secondary)
        }
        .background { PracticeField(practice: practice) }
        // The limit restarts with every key, so reading an exercise twice is fine.
        .task(id: practice.activity) {
            do { try await ContinuousClock().sleep(for: .seconds(90)); practice.cancel(.idle) }
            catch { return }
        }
    }

    private func comparison(_ item: HomeRowComparison, title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).bold()
                Spacer()
                Text("\(item.config.oppositeHandMode.displayName) · \(item.config.timing.holdDelay) ms")
            }
            Text("Word errors \(item.score.accidents)/4 · Missed shortcuts \(item.score.missed)/2")
            Text("Capital errors \(item.score.capitals)/4 · Average delay \(item.score.delay) ms")
        }
    }
}
