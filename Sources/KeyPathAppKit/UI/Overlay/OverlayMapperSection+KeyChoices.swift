import KeyPathRulesCore
import SwiftUI

/// The first page has no recorder, service, or copy of a mapping. Every edit
/// goes through the same behavior slot as in the detailed editor.
struct MapperKeyChoices: View {
    enum Intent: Equatable {
        case key, shortcut, app, hold, advanced, turnOff, shift
        case change(MapperBehaviorRows.Kind)
    }

    let key: String
    let source: String?
    let behaviors: MapperBehaviorRows
    let canTurnOff: Bool
    var shifted: String?
    var reset: (() -> Void)?
    let choose: (Intent) -> Void
    @State private var confirmingReset = false

    /// The symbol alone cannot tell which side to hold.
    static func modifierName(_ action: String) -> String? {
        switch action.lowercased() {
        case "lalt": String(localized: "Left Option")
        case "ralt": String(localized: "Right Option")
        case "lmet": String(localized: "Left Command")
        case "rmet": String(localized: "Right Command")
        case "lctl": String(localized: "Left Control")
        case "rctl": String(localized: "Right Control")
        case "lsft": String(localized: "Left Shift")
        case "rsft": String(localized: "Right Shift")
        default: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(key)
                    .font(.title3.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 7)
                    .frame(minWidth: 40, minHeight: 40)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.primary.opacity(0.15)))
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(behaviors.rows) { row in
                        actionButton(row.kind.triggerPhrase, action: row.action, intent: .change(row.kind), id: row.kind.identifier)
                    }
                    if let shifted {
                        actionButton(String(localized: "With Shift"), action: shifted, intent: .shift, id: "shift")
                    }
                    if source != nil || reset != nil {
                        HStack(spacing: 8) {
                            if let source {
                                Text(source).foregroundStyle(.secondary)
                            }
                            if let reset {
                                Button("Reset") { confirmingReset = true }
                                    .buttonStyle(.link)
                                    .fixedSize()
                                    .accessibilityIdentifier("overlay-mapper-choices-reset")
                                    .help("Reset this key on the current layer")
                                    .confirmationDialog("Reset \(key) on this layer?", isPresented: $confirmingReset, titleVisibility: .visible) {
                                        Button("Reset", role: .destructive, action: reset)
                                            .accessibilityIdentifier("overlay-mapper-confirm-reset")
                                        Button("Cancel", role: .cancel) {}
                                    }
                            }
                        }.font(.caption)
                    }
                }
                .font(.callout)
                .layoutPriority(1)
                Spacer(minLength: 0)
                if canTurnOff {
                    Button { choose(.turnOff) } label: {
                        Image(systemName: "power")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("overlay-mapper-choices-turn-off")
                    .accessibilityLabel("Turn off rule")
                    .help("Turn off rule")
                }
            }
            Divider()
            Text("What do you want this key to do?")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                choice(String(localized: "Send another key"), icon: "keyboard", id: "key", intent: .key)
                choice(String(localized: "Run a shortcut"), icon: "command", id: "shortcut", intent: .shortcut)
                choice(String(localized: "Open an app"), icon: "app", id: "app", intent: .app)
                if let hold = behaviors.additions.first(where: { $0.kind == .hold }) {
                    choice(String(localized: "Do more when held"), icon: "hand.tap", id: "hold", intent: .hold)
                        .disabled(hold.unavailableReason != nil)
                    if let reason = hold.unavailableReason {
                        Text(reason).font(.caption).foregroundStyle(.secondary).padding(.leading, 32)
                    }
                }
            }
            Divider()
            choice(String(localized: "Advanced"), icon: "slider.horizontal.3", id: "advanced", intent: .advanced)
        }
        .padding(.vertical, 8)
    }

    private func actionButton(_ phrase: String, action: String, intent: Intent, id: String) -> some View {
        Button { choose(intent) } label: {
            Text("\(phrase) \(Text(action).bold().foregroundStyle(Color.accentColor))")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("overlay-mapper-change-\(id)")
        .help(String(localized: "Change \(action)"))
    }

    private func choice(_ title: String, icon: String, id: String, intent: Intent) -> some View {
        Button { choose(intent) } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(.tint).frame(width: 18)
                Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(LayerPickerItemButtonStyle())
        .accessibilityIdentifier("overlay-mapper-choose-\(id)")
    }
}

private extension MapperBehaviorRows.Kind {
    var triggerPhrase: String {
        switch self {
        case .tap: String(localized: "When tapped")
        case .hold: String(localized: "When held")
        case .multiTap(2): String(localized: "When double-tapped")
        case .multiTap: String(localized: "When triple-tapped")
        }
    }
}

extension OverlayMapperSection {
    /// Use the same ownership test as Reset to Default. An app, device or
    /// pack must never expose a switch for a different rule on the same key.
    private var ownRule: CustomRule? {
        let info = viewModel.layerAssignmentInput == nil ? nil : viewModel.inputKeyCode.flatMap { layerKeyMap[$0] }
        guard viewModel.currentLayer.caseInsensitiveCompare(editingLayer) == .orderedSame, let input = viewModel.currentInputKanataString(), let kanataViewModel,
              viewModel.selectedAppCondition == nil, viewModel.selectedDeviceCondition == nil,
              info?.overrideBundleID == nil, info?.collectionId == nil else { return nil }
        return LiveKeyboardOverlayController.resettableRule(
            input: input,
            layer: viewModel.currentLayer,
            in: kanataViewModel.customRules, matching: viewModel.presetRuleID
        )
    }

    private var keySource: String? {
        if let app = viewModel.selectedAppCondition { return app.displayName }
        if let device = viewModel.selectedDeviceCondition { return device.displayName }
        if viewModel.layerAssignmentInput != nil, let code = viewModel.inputKeyCode, let id = layerKeyMap[code]?.collectionId,
           let pack = kanataViewModel?.ruleCollections.first(where: { $0.id == id && $0.isEnabled })
        {
            return pack.name
        }
        return ownRule?.isEnabled == true ? String(localized: "Custom rule") : nil
    }

    /// Bind the confirmation to this key and this rule. A pack or a different
    /// layer must never become the target while the dialog is open.
    private var resetChoice: (() -> Void)? {
        if let kanataViewModel {
            guard let rule = ownRule else { return nil }
            return {
                guard ownRule?.id == rule.id else { return }
                Task { await viewModel.resetSelectedRule(rule.id, manager: kanataViewModel.underlyingManager) }
            }
        }
        // The standalone preview has no runtime and edits only the current draft.
        guard let code = viewModel.inputKeyCode, hasAnyModifiedMapping, layerKeyMap[code] == nil else { return nil }
        return {
            guard viewModel.inputKeyCode == code else { return }
            let input = OverlayKeyboardView.keyCodeToKanataName(code)
            viewModel.advancedBehavior.reset()
            viewModel.selectedFolder = nil
            viewModel.selectedScript = nil
            viewModel.selectedLayerOutput = nil
            viewModel.setInputFromKeyClick(keyCode: code, inputLabel: input, outputLabel: input)
            updateConfiguredBehaviorSlots()
        }
    }

    var keyChoices: some View {
        MapperKeyChoices(
            key: viewModel.inputLabel,
            source: keySource,
            behaviors: rowsForKey(usingNames: true),
            canTurnOff: ownRule?.isEnabled == true,
            shifted: !viewModel.canUseShiftedOutput || viewModel.isShiftedOutputDefault ? nil : viewModel.shiftedOutputLabel,
            reset: resetChoice,
            choose: chooseIntent
        )
        .id(ownRule?.id)
        .id(viewModel.inputKeyCode)
        .disabled(viewModel.isSaving || viewModel.isPracticing)
        .saturation(Double(1 - fadeAmount))
        .opacity(Double(1 - fadeAmount * 0.5))
    }

    private func chooseIntent(_ intent: MapperKeyChoices.Intent) {
        if intent != .turnOff { showingEditor = true }
        switch intent {
        case .key: openOutputPicker()
        case .shortcut: viewModel.toggleOutputRecording()
        case .app: openOutputPicker(page: .launchApps)
        case .hold: addBehavior(.hold)
        case .shift:
            selectedTapOutputMode = .shifted
            viewModel.toggleShiftedOutputRecording()
        case let .change(kind):
            selectBehavior(kind)
            openOutputPicker()
        case .turnOff:
            guard let rule = ownRule, rule.isEnabled, let kanataViewModel, viewModel.loadedRuleIsCurrent(kanataViewModel.underlyingManager) else { return }
            let editor = viewModel.editorIdentity
            viewModel.isSaving = true
            Task {
                defer { viewModel.isSaving = false }
                guard editor == viewModel.editorIdentity, await kanataViewModel.toggleCustomRule(rule.id, enabled: false, expected: rule) == true, editor == viewModel.editorIdentity else { return }
                viewModel.finishedTurningOff(rule.id, manager: kanataViewModel.underlyingManager)
            }
        case .advanced: break
        }
    }

    var backToKeyChoices: some View {
        Button {
            if isAnyRecordingActive { cancelAllRecording() }
            selectedBehaviorSlot = .tap
            selectedTapCount = 1
            selectedTapOutputMode = .default
            showingEditor = false
        } label: {
            Label("Back to choices", systemImage: "chevron.left")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("overlay-mapper-back-to-choices")
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
