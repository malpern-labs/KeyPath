import KeyPathRulesCore
import SwiftUI

/// The pack install preview (ADR-039 §5, decision 4): shown only when the
/// admission engine found a choice to make or something that blocks.
struct PackInstallPreviewState: Identifiable {
    let id = UUID()
    let pack: Pack
    let preview: PackInstallPreview
}

struct PackInstallPreviewSheet: View {
    let state: PackInstallPreviewState
    /// Called with what the user chose to turn off or remove.
    let onInstall: (_ disablingCollections: Set<UUID>, _ disablingRules: Set<UUID>, _ removingPacks: Set<String>) -> Void
    let onCancel: () -> Void

    @State private var chosenDisable: Set<UUID>
    @State private var chosenRemove: Set<String>

    init(state: PackInstallPreviewState,
         onInstall: @escaping (Set<UUID>, Set<UUID>, Set<String>) -> Void,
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
        return state.preview.replacement?.explanation
            ?? String(localized: "Choose what to turn off to install \(state.pack.name).")
    }

    private var confirmLabel: String {
        if !canInstall { return String(localized: "OK") }
        if state.preview.replacement != nil { return String(localized: "Switch to \(state.pack.name)") }
        return String(localized: "Install")
    }

    private var canConfirmChoices: Bool {
        guard canInstall, state.preview.needsChoice else { return true }
        if state.preview.replacement != nil {
            return chosenDisable.count == state.preview.disableOptions.count && chosenRemove.isEmpty
        }
        if state.pack.isSystemPack {
            return state.preview.items.allSatisfy { $0.severity != .needsChoice || !$0.presentation.options.isEmpty }
                && chosenDisable.count == state.preview.disableOptions.count
                && chosenRemove.count == state.preview.removeOptions.count
        }
        return !chosenDisable.isEmpty || !chosenRemove.isEmpty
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
                        if !state.preview.disableOptions.isEmpty || !state.preview.removeOptions.isEmpty {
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
                        let rules = Set(chosenDisableRules)
                        let requiredRemovals = state.preview.replacement.map { [$0.packID] } ?? []
                        onInstall(chosenDisable.subtracting(rules), rules, chosenRemove.union(requiredRemovals))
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

    /// Collections are toggled by `additionalCollectionIDsToDisable`; custom rules
    /// are turned off in memory before the install. Both are chosen by id here.
    private var chosenDisableRules: [UUID] {
        state.preview.disableOptions
            .filter { if case .customRule = $0.subject { return chosenDisable.contains($0.id) }; return false }
            .map(\.id)
    }

    private var resolutionChoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(state.preview.disableOptions, id: \.id) { entry in
                Toggle(entry.label, isOn: binding(forID: entry.id))
                    .accessibilityIdentifier("pack-install-preview-disable-\(entry.id.uuidString)")
            }
            ForEach(state.preview.removeOptions, id: \.packID) { entry in
                Toggle(entry.label, isOn: binding(forPack: entry.packID))
                    .accessibilityIdentifier("pack-install-preview-remove-\(entry.packID)")
            }
        }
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
