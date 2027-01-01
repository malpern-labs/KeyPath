import KeyPathRulesCore
import SwiftUI

/// The pack install preview (ADR-039 §5, decision 4): shown only when the
/// admission engine found a choice to make or something that blocks.
struct PackInstallPreviewState: Identifiable {
    let id = UUID()
    let pack: Pack
    let preview: PackInstallPreview
    /// A pack already turned off to make room, so that one Undo brings it back too.
    var following: PackChange?
    /// The option whose choice asked to turn this pack on, saved once it is.
    var edit: (@MainActor () async -> Void)?
}

struct PackInstallPreviewSheet: View {
    let state: PackInstallPreviewState
    let onInstall: (PackInstallAdmission) -> Void
    let onCancel: () -> Void

    @State private var chosenDisable: Set<UUID>
    @State private var chosenRemove: Set<String>
    @State private var chosenSkips: Set<PackInstallPreview.Binding> = []

    init(state: PackInstallPreviewState,
         onInstall: @escaping (PackInstallAdmission) -> Void,
         onCancel: @escaping () -> Void)
    {
        self.state = state
        self.onInstall = onInstall
        self.onCancel = onCancel
        // Default to every offered resolution on, so one click installs.
        _chosenDisable = State(initialValue: Set(state.preview.disableOptions.map(\.id)))
        _chosenRemove = State(initialValue: Set(state.preview.removeOptions.map(\.packID)))
    }

    private var canInstall: Bool {
        // A block with no resolution offered here (a missing app) stays a block.
        !state.preview.blockingItems.contains { item in
            item.presentation.options.isEmpty || item.presentation.options.allSatisfy {
                if case .installApp = $0.fix { return true }
                return false
            }
        }
    }

    private var title: String {
        if state.preview.isBlocked {
            return String(localized: "\(state.pack.name) can't be installed yet")
        }
        if state.preview.replacement != nil {
            return String(localized: "Switch to \(state.pack.name)?")
        }
        return String(localized: "Install \(state.pack.name)?")
    }

    private var explanation: String? {
        if state.preview.isBlocked { return nil }
        if !skipOptions.isEmpty {
            return String(localized: "Skip a binding to keep your current shortcut.")
        }
        return state.preview.replacement?.explanation
            ?? String(localized: "Choose what to turn off to install \(state.pack.name).")
    }

    private var confirmLabel: String {
        if !canInstall { return String(localized: "OK") }
        if state.preview.replacement != nil { return String(localized: "Switch to \(state.pack.name)") }
        return String(localized: "Install")
    }

    private var unresolvedItems: [PackInstallPreview.Item] {
        state.preview.items.filter { item in
            item.skipOptions.isEmpty || !item.skipOptions.allSatisfy { chosenSkips.contains($0.id) }
        }
    }

    private var unresolvedSubjects: Set<AdmissionSubject> {
        Set(unresolvedItems.flatMap { $0.presentation.options.map(\.subject) })
    }

    private var disableOptions: [(subject: AdmissionSubject, id: UUID, label: String)] {
        let subjects = unresolvedSubjects
        return state.preview.disableOptions.filter { subjects.contains($0.subject) }
    }

    private var removeOptions: [(packID: String, label: String)] {
        let subjects = unresolvedSubjects
        return state.preview.removeOptions.filter { subjects.contains(.pack($0.packID)) }
    }

    private var selectedRemovals: Set<String> {
        chosenRemove.intersection(removeOptions.map(\.packID))
    }

    private var skipOptions: [PackInstallPreview.SkipOption] {
        var seen: Set<PackInstallPreview.Binding> = []
        return state.preview.items.flatMap(\.skipOptions).filter { seen.insert($0.id).inserted }
    }

    private var canConfirmChoices: Bool {
        guard canInstall else { return true }
        let removals = selectedRemovals
        if state.preview.replacement != nil, !removals.isEmpty { return false }
        return unresolvedItems.allSatisfy { item in
            guard item.severity == .needsChoice else { return true }
            return !item.presentation.options.isEmpty && item.presentation.options.allSatisfy { option in
                switch option.subject {
                case let .collection(id), let .customRule(id): chosenDisable.contains(id)
                case let .pack(id): removals.contains(id)
                case .named: false
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.title2.weight(.semibold))
                if let explanation {
                    Text(explanation)
                        .font(.body)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)

            if !state.preview.items.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(state.preview.items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Label(item.presentation.title, systemImage: icon(for: item.severity))
                                    .font(.body.weight(.semibold))
                                Text(item.presentation.explanation)
                                    .font(.callout)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                ForEach(item.presentation.options) { option in
                                    if case let .installApp(name, _) = option.fix {
                                        Link("Get \(name)", destination: URL(string: "https://kindavim.app")!)
                                            .font(.callout)
                                    }
                                }
                            }
                        }
                        if !skipOptions.isEmpty || !disableOptions.isEmpty || !removeOptions.isEmpty {
                            resolutionChoices
                        }
                    }
                    .padding(20)
                }
                .frame(maxHeight: 360)
            }

            Divider()

            HStack {
                Button(state.preview.replacement.map { String(localized: "Keep \($0.name)") } ?? String(localized: "Cancel"),
                       role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("pack-install-preview-cancel")
                Spacer()
                Button(confirmLabel) {
                    if canInstall {
                        let rules = Set(disableOptions.compactMap { option in
                            if case .customRule = option.subject, chosenDisable.contains(option.id) { return option.id }
                            return nil
                        })
                        let collections = Set(disableOptions.compactMap { option in
                            if case .collection = option.subject, chosenDisable.contains(option.id) { return option.id }
                            return nil
                        })
                        let requiredRemovals = state.preview.replacement.map { [$0.packID] } ?? []
                        onInstall(.confirmed(disablingCollections: collections, disablingRules: rules,
                                             removingPacks: selectedRemovals.union(requiredRemovals), skippingBindings: chosenSkips))
                    } else {
                        onCancel()
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canConfirmChoices)
                .accessibilityIdentifier("pack-install-preview-confirm")
            }
            .padding(20)
        }
        .frame(width: 460)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var resolutionChoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(skipOptions) { option in
                Toggle("Skip \(option.label)", isOn: binding(forSkip: option.id))
                    .accessibilityIdentifier("pack-install-preview-skip-\(String(describing: option.id))")
            }
            ForEach(disableOptions, id: \.id) { entry in
                Toggle(entry.label, isOn: binding(forID: entry.id))
                    .accessibilityIdentifier("pack-install-preview-disable-\(entry.id.uuidString)")
            }
            ForEach(removeOptions, id: \.packID) { entry in
                Toggle(entry.label, isOn: binding(forPack: entry.packID))
                    .accessibilityIdentifier("pack-install-preview-remove-\(entry.packID)")
            }
        }
    }

    private func binding(forSkip id: PackInstallPreview.Binding) -> Binding<Bool> {
        Binding(get: { chosenSkips.contains(id) },
                set: { on in if on { chosenSkips.insert(id) } else { chosenSkips.remove(id) } })
    }

    private func binding(forID id: UUID) -> Binding<Bool> {
        Binding(get: { chosenDisable.contains(id) },
                set: { on in if on { chosenDisable.insert(id) } else { chosenDisable.remove(id) } })
    }

    private func binding(forPack id: String) -> Binding<Bool> {
        Binding(get: { chosenRemove.contains(id) },
                set: { on in if on { chosenRemove.insert(id) } else { chosenRemove.remove(id) } })
    }

    private func icon(for severity: AdmissionVerdict.Severity) -> String {
        switch severity {
        case .blocking: "xmark.octagon"
        case .needsChoice: "exclamationmark.triangle"
        case .advisory: "info.circle"
        case .automatic: "checkmark.circle"
        }
    }
}
