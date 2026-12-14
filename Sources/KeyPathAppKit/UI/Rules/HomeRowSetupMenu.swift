import KeyPathRulesCore
import SwiftUI

struct HomeRowSetupMenu: View {
    @Environment(KanataViewModel.self) private var manager
    @Binding var config: HomeRowModsConfig
    let enabled: Bool
    let layout: LogicalKeymap
    @State private var undo: (before: HomeRowModsConfig, after: HomeRowModsConfig)?
    @Binding var saving: Bool
    @State private var errorMessage: String?

    /// The editor is optimistic while individual keys and sliders are saving.
    /// Wait for its revision before allowing a setup or Undo to replace it.
    private var isCurrent: Bool {
        guard let live = manager.ruleCollections.first(where: { $0.id == RuleCollectionIdentifier.homeRowMods }) else {
            return !enabled && config == HomeRowModsConfig()
        }
        return live.isEnabled == enabled && live.configuration.homeRowModsConfig == config
    }

    var body: some View {
        let selected = HomeRowSetup.allCases.first { Set($0.keys) == config.enabledKeys }
        HStack {
            Menu {
                ForEach(HomeRowSetup.allCases, id: \.self) { setup in
                    Button {
                        apply(setup.applying(to: config))
                    } label: {
                        let title = setup.title(for: config) + "  ·  " + setup.labels(in: layout)
                        if selected == setup {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                    .disabled(selected == setup)
                    .accessibilityIdentifier("home-row-mods-setup-\(setup)")
                }
            } label: {
                Text(selected?.title(for: config) ?? String(localized: "Custom"))
            }
            .fixedSize()
            .accessibilityLabel("Active home row keys")
            .accessibilityValue(selected?.labels(in: layout) ?? String(localized: "Custom"))
            .accessibilityIdentifier("home-row-mods-setup")
            .help("Choose active keys without changing your modifiers or timing.")
            if let undo, config == undo.after {
                Button("Undo") { apply(undo.before, restoring: true) }
                    .accessibilityIdentifier("home-row-mods-undo-setup")
            }
        }
        .controlSize(.small)
        .disabled(!isCurrent)
        .onChange(of: config) { _, next in
            if next != undo?.after { undo = nil }
        }
        .onChange(of: enabled) { undo = nil }
        .alert("Couldn’t change home row keys", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
                .accessibilityIdentifier("home-row-mods-setup-error-ok")
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func apply(_ next: HomeRowModsConfig, restoring: Bool = false) {
        guard !saving, isCurrent else { return }
        let original = config
        saving = true
        Task { @MainActor in
            defer { saving = false }
            let runtime = manager.underlyingManager
            let result = await runtime.ruleCollectionsManager.changeHomeRowKeys(from: original, to: next, enabled: enabled)
            runtime.refreshRuleMappings()
            if config == original, let live = manager.ruleCollections.first(where: { $0.id == RuleCollectionIdentifier.homeRowMods })?.configuration.homeRowModsConfig {
                config = live
            }
            switch result {
            case .saved:
                undo = restoring ? nil : (original, next)
            case let .conflict(name):
                errorMessage = String(localized: "Some of these keys are already used by \(name). Change that rule first.")
            case .unavailable:
                errorMessage = String(localized: "Check your current Home Row Mods settings and try again.")
            }
        }
    }
}
