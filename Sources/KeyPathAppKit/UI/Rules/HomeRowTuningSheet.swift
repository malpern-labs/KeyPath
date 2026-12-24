import KeyPathCore
import KeyPathRulesCore
import SwiftUI

struct HomeRowTuningButton: View {
    @Environment(KanataViewModel.self) private var manager
    @AppStorage(KeymapPreferences.keymapIdKey) private var layout = LogicalKeymap.defaultId
    @State private var showing = false
    let config: HomeRowModsConfig
    let save: (HomeRowModsConfig, HomeRowModsConfig) async -> Void

    private var available: Bool {
        layout == LogicalKeymap.defaultId && HomeRowReplay.supports(config)
    }

    var body: some View {
        HStack(spacing: 12) {
            Button("Tune Typing…") { showing = true }
                .accessibilityIdentifier("hrm-tune")
                .disabled(!available)
            if !available {
                Text("Needs QWERTY, A as Shift, J as Command, opposite-hand detection and shared timing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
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

struct HomeRowTuningSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var practice: HomeRowPractice
    @State private var goal = HomeRowGoal.balance
    @State private var baseline: HomeRowComparison?
    @State private var suggestion: HomeRowComparison?
    @State private var failed = false
    @State private var saving = false
    @FocusState private var trying: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var applied = false
    @State private var original: HomeRowModsConfig
    @State private var capsLockOn = false
    @State private var tryout = ""
    let session: HomeRowPause
    let save: (HomeRowModsConfig, HomeRowModsConfig) async -> Bool

    static let size = CGSize(width: HomeRowPracticeStage.width, height: 560)

    init(original: HomeRowModsConfig, session: HomeRowPause, practice: HomeRowPractice? = nil,
         baseline: HomeRowComparison? = nil, suggestion: HomeRowComparison? = nil, applied: Bool = false,
         save: @escaping (HomeRowModsConfig, HomeRowModsConfig) async -> Bool)
    {
        _original = State(initialValue: original)
        _practice = State(initialValue: practice ?? HomeRowPractice(session: session))
        _baseline = State(initialValue: baseline)
        _suggestion = State(initialValue: suggestion)
        _applied = State(initialValue: applied)
        self.session = session
        self.save = save
    }

    private var busy: Bool {
        [.pausing, .typing, .restoring].contains(practice.phase) || saving
    }

    /// The keyboard stays put and the sheet keeps one size: from step to step
    /// only the words and the lights change.
    var body: some View {
        ZStack(alignment: .bottom) {
            backdrop
            HomeRowPracticeStage(mode: stage)
            content
                .padding(.horizontal, 56)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 30)
                .padding(.bottom, HomeRowPracticeStage.height - 62)
            corners
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .interactiveDismissDisabled(busy)
        .onDisappear { practice.cancel() }
    }

    private var backdrop: some View {
        let palette = KeyboardStagePalette(displayMode: .init(
            appearance: colorScheme == .dark ? .dark : .light,
            reduceMotion: false, reduceTransparency: reduceTransparency, increaseContrast: contrast == .increased
        ))
        return palette.backgroundBottom.color.accessibilityHidden(true)
    }

    private var stage: HomeRowPracticeStage.Mode {
        switch practice.phase {
        case .ready: .homeRow
        case .pausing: .hands
        case .typing: .exercise(practice.current.exercise, count: practice.current.count, held: practice.current.held)
        case .complete: suggestion == nil && baseline == nil ? .resting : .homeRow
        case .restoring, .interrupted, .failed: .resting
        }
    }

    /// Leaving is always in the same corner and never competes with the step.
    private var corners: some View {
        HStack {
            if busy {
                if practice.phase != .restoring, !saving {
                    Button("Stop") { practice.cancel() }.accessibilityIdentifier("hrm-tune-stop")
                        .keyboardShortcut(.cancelAction)
                }
            } else if !applied || failed {
                Button("Close") { dismiss() }.accessibilityIdentifier("hrm-tune-close").keyboardShortcut(.cancelAction)
            }
            Spacer()
            if practice.phase == .typing {
                HomeRowPracticeProgress(finished: practice.trials.count, total: practice.total)
            }
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var content: some View {
        switch practice.phase {
        case .ready:
            HomeRowTuningMessage(title: "What gets in your way?", detail: Text("Pick one, then type what lights up for about a minute.")) {
                if capsLockOn {
                    Text("Caps Lock is on. Press it once to turn it off.").foregroundStyle(.orange)
                }
                answers
            }
            .onModifierKeysChanged(mask: .capsLock, initial: true) { _, keys in capsLockOn = keys.contains(.capsLock) }
        case .pausing:
            HomeRowTuningMessage(title: "Hands on the home row", detail: Text("Index fingers on F and J. Remapping pauses while you practice.")) {}
        case .typing: exercise
        case .restoring:
            HomeRowTuningMessage(title: "Lift your hands", detail: Text("Remapping comes back when every key is up.")) {}
        case .failed:
            HomeRowTuningMessage(
                title: "Remapping may be off",
                detail: Text("KeyPath couldn’t confirm remapping is running. Release all keys, then open Status and start remapping if it’s off.")
            ) {}
        case .interrupted:
            HomeRowTuningMessage(title: "Paused", detail: Text(HomeRowGuidance.interruption(practice.interruption))) {
                HStack(spacing: 12) {
                    if !practice.trials.isEmpty {
                        secondary("Start Over", id: "hrm-tune-start-over") { practice = HomeRowPractice(session: session) }
                    }
                    primary("Continue", id: "hrm-tune-continue") { Task { await practice.start() } }
                }
            }
        case .complete: outcome
        }
    }

    @ViewBuilder
    private var outcome: some View {
        if failed {
            HomeRowTuningMessage(
                title: "Something changed",
                detail: Text("KeyPath couldn’t verify the comparison or settings. Check Home Row Mods before trying again.")
            ) {}
        } else if applied {
            tryIt
        } else if let baseline {
            HomeRowTuningMessage(
                title: suggestion == nil ? "Your timing already fits" : "Found a better fit",
                detail: Text(HomeRowGuidance.outcome(baseline.score, suggestion?.score))
            ) {
                HStack(spacing: 12) {
                    secondary("Practice Again", id: "hrm-tune-retry") {
                        self.baseline = nil
                        suggestion = nil
                        practice = HomeRowPractice(session: session)
                    }
                    if suggestion != nil { primary("Use This Timing", id: "hrm-tune-apply") { apply() } }
                }
            }
        } else {
            HomeRowTuningMessage(title: "Comparing", detail: Text("Replaying what you typed with other timings.")) {}
                .task { await compare() }
        }
    }

    /// Each answer starts the practice, so there is nothing to set first.
    private var answers: some View {
        HStack(spacing: 10) {
            answer("Accidental shortcuts", .accidents, id: "accidents")
            answer("Missed shortcuts", .shortcuts, id: "shortcuts")
            answer("Capital letters", .capitals, id: "capitals")
            answer("Slow letters", .delay, id: "delay")
            answer("Not sure", .balance, id: "balance")
        }
        .fixedSize()
    }

    private func answer(_ title: LocalizedStringKey, _ choice: HomeRowGoal, id: String) -> some View {
        Button {
            goal = choice
            Task { await practice.start() }
        } label: {
            Text(title).font(.body.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 9)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hrm-tune-start-\(id)")
    }

    /// The saved timing is live here, so this is the real thing, not practice.
    private var tryIt: some View {
        VStack(spacing: 14) {
            TextField("Try it here", text: $tryout)
                .textFieldStyle(.plain)
                .font(.system(size: 44, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.center)
                .focused($trying)
                .onAppear { trying = true }
                .accessibilityIdentifier("hrm-tune-tryout")
            Text("Your new timing is on. Hold A and tap I for a capital.").font(.title3).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                secondary("Undo", id: "hrm-tune-undo") { apply() }
                primary("Done", id: "hrm-tune-done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.top, 6)
        }
    }

    private func primary(_ title: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(saving).accessibilityIdentifier(id)
    }

    private func secondary(_ title: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.bordered).controlSize(.large)
            .disabled(saving).accessibilityIdentifier(id)
    }

    private func apply() {
        guard let suggestion else { return }
        saving = true
        Task {
            let ok = await save(applied ? suggestion.config : original, applied ? original : suggestion.config)
            saving = false
            if ok { applied.toggle() } else { failed = true }
        }
    }

    private func compare() async {
        do {
            let result = try await HomeRowReplay.compare(original, trials: practice.trials, goal: goal)
            try Task.checkCancellation()
            suggestion = result.1
            baseline = result.0
            // The timings have done their job; don't keep them.
            practice.discard()
        } catch is CancellationError {
        } catch { failed = true }
    }

    private var exercise: some View {
        HomeRowExerciseView(trial: practice.current, slip: practice.slip, slips: practice.slips, finished: practice.trials.count, total: practice.total)
            .background { PracticeField(practice: practice) }
            // The limit restarts with every key, so reading an exercise twice is fine.
            .task(id: practice.activity) {
                do { try await ContinuousClock().sleep(for: .seconds(90)); practice.cancel(.idle) }
                catch { return }
            }
    }
}

/// One thought: a headline, a line, and whatever there is to press.
struct HomeRowTuningMessage<Actions: View>: View {
    let title: LocalizedStringKey
    let detail: Text
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 10) {
            Text(title).font(.system(size: 38, weight: .semibold, design: .rounded)).accessibilityAddTraits(.isHeader)
            detail.font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 14) { actions }.padding(.top, 10)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 560)
    }
}
