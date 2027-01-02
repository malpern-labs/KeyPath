import KeyPathCore
import KeyPathRulesCore
import SwiftUI

typealias RuleSetupApply = @MainActor ([UUID]) async -> SaveResult

@MainActor
final class RuleSetupSession: Identifiable {
    let id = UUID()
    let context: RulePrerequisiteResolutionContext
    private let save: RuleSetupApply
    private var isSaving = false
    private var isCancelled = false
    private var completion: ((SaveResult) -> Void)?

    init(context: RulePrerequisiteResolutionContext, apply: @escaping RuleSetupApply,
         completion: @escaping (SaveResult) -> Void)
    {
        self.context = context
        save = apply
        self.completion = completion
    }

    func apply(_ providers: [UUID]) async -> SaveResult {
        isSaving = true
        let result = await save(providers)
        isSaving = false
        if !result.success, isCancelled { finish(result) }
        return result
    }

    /// A save that has begun ends first, and cannot be tried again.
    func cancelUnlessSaving() {
        isCancelled = true
        if !isSaving { finish(.failure(CancellationError())) }
    }

    func finish(_ result: SaveResult) {
        let callback = completion
        completion = nil
        callback?(result)
    }

    var initialSelections: [Int: UUID] {
        Dictionary(uniqueKeysWithValues: context.prerequisites.enumerated().compactMap { index, requirement in
            guard let provider = providers(for: requirement).first else { return nil }
            return (index, provider.id)
        })
    }

    func providers(for requirement: RulePrerequisite) -> [RuleCollection] {
        var providers = context.availableProviders.filter { requirement.availableProviderCollectionIDs.contains($0.id) }
        if let leader = providers.firstIndex(where: { $0.id == RuleCollectionIdentifier.leaderKey }) {
            providers.insert(providers.remove(at: leader), at: 0)
        }
        return providers
    }
}

struct RuleSetupSheet: View {
    let session: RuleSetupSession
    @Environment(\.services) private var services
    @Environment(KanataViewModel.self) private var kanataManager
    @State private var selections: [Int: UUID]
    @State private var saving = false
    @State private var error: String?

    init(session: RuleSetupSession) {
        self.session = session
        _selections = State(initialValue: session.initialSelections)
    }

    private var selectedIDs: [UUID] {
        Array(Set(selections.values)).sorted { $0.uuidString < $1.uuidString }
    }

    private var selectedNames: [String] {
        session.context.availableProviders.filter { selectedIDs.contains($0.id) }.map(\.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.sectionGap) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Set up \(session.context.candidate.name)").font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(setupDescription).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .vertical) {
                providerChoices.fixedSize(horizontal: false, vertical: true)
                ScrollView { providerChoices }
            }
            .frame(maxHeight: 260)

            if !selectedNames.isEmpty {
                Text("Also turns on \(selectedNames.formatted(.list(type: .and))).")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("rule-setup-error")
            }
            Divider()
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { session.finish(.failure(CancellationError())) }
                    .settingsAction().keyboardShortcut(.cancelAction)
                    .disabled(saving).accessibilityIdentifier("rule-setup-cancel")
                Button(saving ? String(localized: "Enabling…") : String(localized: "Enable \(session.context.candidate.name)")) {
                    saving = true
                    error = nil
                    Task { @MainActor in
                        let result = await session.apply(selectedIDs)
                        saving = false
                        if result.success { session.finish(result) }
                        else { error = result.error?.localizedDescription ?? String(localized: "Could not save. Your existing rules were kept. Try again.") }
                    }
                }
                .settingsPrimaryAction().keyboardShortcut(.defaultAction)
                .disabled(saving || selections.count != session.context.prerequisites.count)
                .accessibilityIdentifier("rule-setup-enable")
            }
        }
        .padding(SettingsDesign.pageInset)
        .frame(width: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .onExitCommand { if !saving { session.finish(.failure(CancellationError())) } }
        // Closing the Settings window removes the sheet without a choice; resolve
        // the waiting save. While applying, the apply's own result finishes it.
        .onDisappear { if !saving { session.finish(.failure(CancellationError())) } }
    }

    private var providerChoices: some View {
        VStack(alignment: .leading, spacing: SettingsDesign.sectionContentGap) {
            ForEach(Array(session.context.prerequisites.enumerated()), id: \.offset) { index, requirement in
                let providers = session.providers(for: requirement)
                if providers.isEmpty {
                    Label("No compatible supporting rule is available.", systemImage: "exclamationmark.triangle")
                } else {
                    VStack(spacing: SettingsDesign.optionGap) {
                        ForEach(providers) { provider in
                            providerChoice(provider, index: index)
                        }
                    }
                }
            }
        }
    }

    private var setupDescription: String {
        let candidate = session.context.candidate
        if candidate.id == RuleCollectionIdentifier.deleteRemap {
            switch candidate.configuration.singleKeyPickerConfig?.selectedOutput {
            case "A-bspc": return String(localized: "Choose a shortcut to delete a word.")
            case "M-bspc": return String(localized: "Choose a shortcut to delete to the start of the line.")
            default: return String(localized: "Choose a shortcut to delete the character after the cursor.")
            }
        }
        return String(localized: "Choose how to activate your shortcuts.")
    }

    private func providerChoice(_ provider: RuleCollection, index: Int) -> some View {
        let isSelected = selections[index] == provider.id
        let icon = provider.id == RuleCollectionIdentifier.vimNavigation ? "v.square" : provider.icon ?? "keyboard"
        return SettingsOptionCard(
            identifier: "rule-setup-provider-\(provider.id)",
            icon: icon,
            title: provider.name,
            subtitle: activationDescription(for: provider),
            isSelected: isSelected,
            subtitleStyle: .secondary
        ) {
            selections[index] = provider.id
            error = nil
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .disabled(saving)
    }

    private func activationDescription(for provider: RuleCollection) -> String {
        let candidateID = session.context.candidate.id
        if candidateID == RuleCollectionIdentifier.deleteRemap,
           let config = provider.configuration.homeRowLayerTogglesConfig
        {
            let navigation = RuleLayerIdentifier(.navigation)
            let keys = config.enabledKeys.sorted().filter {
                config.layerAssignments[$0].map { RuleLayerIdentifier($0) } == navigation
            }
            if !keys.isEmpty {
                let key = keys.map(KeyDisplayFormatter.format).formatted(.list(type: .or))
                return deleteShortcut(activationKey: key, whileHeld: config.toggleMode == .whileHeld)
            }
        }
        let input: String
        if provider.id == RuleCollectionIdentifier.leaderKey {
            let config = provider.configuration.singleKeyPickerConfig
            input = config?.selectedOutput ?? config?.presetOptions.first?.output ?? services.preferences.leaderKeyPreference.key
        } else if candidateID == RuleCollectionIdentifier.deleteRemap,
                  let activator = provider.momentaryActivator,
                  activator.sourceLayer == .base, activator.targetLayer == .navigation
        {
            input = activator.input
        } else {
            return provider.activationHint ?? provider.summary
        }

        let key = KeyDisplayFormatter.nameWithSymbol(input)
        let leader = LeaderKeyPreference(key: input, targetLayer: .navigation, enabled: true)
        if candidateID == RuleCollectionIdentifier.sequences {
            return leader.opensSequencesOnTap ? String(localized: "Tap \(key) to start a sequence") : String(localized: "Hold and release \(key)")
        }
        let hold = services.preferences.navigationMode(in: kanataManager.ruleCollections, leader: leader) == .holdToShow
        switch candidateID {
        case RuleCollectionIdentifier.deleteRemap:
            return deleteShortcut(activationKey: key, whileHeld: hold)
        case RuleCollectionIdentifier.windowSnapping:
            return hold ? String(localized: "Hold \(key), then press W and a window shortcut") : String(localized: "Hold and release \(key), then press W and a window shortcut")
        default:
            return hold ? String(localized: "Hold \(key)") : String(localized: "Hold and release \(key)")
        }
    }

    private func deleteShortcut(activationKey key: String, whileHeld: Bool) -> String {
        whileHeld ? String(localized: "Hold \(key) and press Delete") : String(localized: "Hold and release \(key), then press Delete")
    }
}
