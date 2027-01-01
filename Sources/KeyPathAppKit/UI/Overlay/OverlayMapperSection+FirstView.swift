import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// Where the Mapper is: what the key does and what it could do, or every control.
enum MapperStep: Equatable {
    case start
    case moreChoices
}

extension OverlayMapperSection {
    private var mapperLayer: RuleCollectionLayer {
        KeyMappingFormatter.layerFromString(viewModel.currentLayer)
    }

    var selectedKeyName: String? {
        let name = viewModel.inputKeyCode.map { OverlayKeyboardView.keyCodeToKanataName($0) } ?? viewModel.currentInputKanataString()
        return name.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// What the selected key does now, and where that came from.
    var keyAnswer: KeyAnswer? {
        guard let kanataViewModel, let key = selectedKeyName else { return nil }
        return SavedRules(collections: kanataViewModel.ruleCollections, customRules: kanataViewModel.customRules)
            .answer(for: key, layer: mapperLayer)
    }

    var firstView: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let change = viewModel.change, change.listens {
                        waitingView(change)
                    } else if let answer = keyAnswer {
                        answerView(answer)
                    } else {
                        questionView
                    }
                }
                .disabled(viewModel.isSaving)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: viewModel.change?.id)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            // Below the choices rather than among them, so a message is never out of sight.
            MapperStatusLine(
                message: viewModel.statusMessage,
                isError: viewModel.statusIsError,
                practice: viewModel.isPracticing ? viewModel.tryIt : nil,
                onTryIt: viewModel.isPracticing ? nil : viewModel.tryIt.map { tryIt in { viewModel.startPractice(tryIt) } },
                onUndo: viewModel.statusUndo == nil ? nil : { viewModel.undoFromStatus() },
                onDismiss: viewModel.statusWaitsForAnswer ? { viewModel.dismissStatus() } : nil
            )
            .padding(.bottom, 8)
        }
        .saturation(Double(1 - fadeAmount))
        .opacity(Double(1 - fadeAmount * 0.5))
        // The picker belongs to this view too, so Open an App needs no extra step.
        .windowAnchoredPopover(isPresented: $isSystemActionPickerOpen) { systemActionPopover }
    }

    // MARK: - The question

    private var questionView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                MapperSmallKeycap(label: keycapLabel)
                Text("What do you want this key to do?")
                    .font(.system(size: 14, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.bottom, 8)
            MapperChoiceRow(title: String(localized: "Type another key"), icon: "keyboard", identifier: "type-key") { start(.key) }
            MapperChoiceRow(title: String(localized: "Press a shortcut"), icon: "command", identifier: "shortcut") { start(.shortcut) }
            MapperChoiceRow(title: String(localized: "Open an app"), icon: "square.grid.2x2", identifier: "open-app") { start(.app) }
            MapperChoiceRow(title: String(localized: "Something different when held"), icon: "hand.point.down", identifier: "hold") {
                start(.hold)
            }
            moreChoicesRow
        }
    }

    private var moreChoicesRow: some View {
        MapperChoiceRow(title: String(localized: "More choices"), icon: "ellipsis", identifier: "more", isQuiet: true) { openMoreChoices() }
    }

    private var keycapLabel: String {
        MapperKeycapView.keycapWord(viewModel.inputLabel)
    }

    // MARK: - Waiting for a key

    private func waitingView(_ change: KeyChange) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                MapperSmallKeycap(label: MapperKeycapView.keycapWord(change.keyLabel))
                Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                MapperSmallKeycap(label: "?", isWaiting: true).accessibilityHidden(true)
            }
            .padding(.bottom, 12)
            Text(waitingTitle(change.ask))
                .font(.system(size: 14, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)
            if change.ask != .shortcut {
                Text("Or click it on the keyboard")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Button(String(localized: "Cancel")) { viewModel.cancelChange() }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 16)
                .accessibilityIdentifier("overlay-mapper-first-cancel")
        }
        .accessibilityElement(children: .contain)
    }

    private func waitingTitle(_ ask: KeyChange.Ask) -> String {
        switch ask {
        case .key, .app: String(localized: "Press the key you want")
        case .shortcut: String(localized: "Press the shortcut you want")
        case .hold: String(localized: "Press what you want when it's held")
        }
    }

    // MARK: - A key that does something

    private func answerView(_ answer: KeyAnswer) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MapperSmallKeycap(label: keycapLabel).padding(.bottom, 12)
            if answer.parts.isEmpty || answer.dependsOnKeyboard {
                Text(answer.dependsOnKeyboard
                    ? "What this key does depends on the keyboard. See More choices."
                    : "This key does something special. See More choices.")
                    .font(.system(size: 14))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                FlowLayout(spacing: 5) {
                    ForEach(Array(answer.parts.enumerated()), id: \.element.trigger) { index, part in
                        Text(KeyAnswerSentence.lead(part.trigger, isFirst: index == 0))
                        let canChange = answer.canChange(part.trigger)
                        let label = HStack(spacing: 0) {
                            Text(KeyAnswerSentence.action(part.action)).foregroundStyle(canChange ? Color.accentColor : .primary)
                                .fontWeight(.medium).underline(canChange, color: Color.accentColor.opacity(0.4))
                            if index < answer.parts.count - 1 { Text(verbatim: ",") }
                        }
                        if canChange {
                            Button { change(part.trigger) } label: { label }
                                .buttonStyle(.plain)
                                .help(String(localized: "Change this"))
                                .accessibilityIdentifier("overlay-mapper-first-part-\(index)")
                                .accessibilityLabel("\(KeyAnswerSentence.lead(part.trigger, isFirst: true)) \(KeyAnswerSentence.action(part.action))")
                                .accessibilityHint(String(localized: "Change this"))
                        } else {
                            label
                        }
                    }
                }
                .font(.system(size: 14))
            }
            // The header names the layer on the keyboard, which may not be this rule's.
            if viewModel.layerFromString(viewModel.currentLayer) != .base {
                Text("On the \(LayerInfo.displayName(for: viewModel.currentLayer)) layer")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .accessibilityIdentifier("overlay-mapper-first-layer")
            }
            if let origin = origin(of: answer) {
                Text("From \(origin)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .accessibilityIdentifier("overlay-mapper-first-origin")
            }
            Spacer().frame(height: 12)
            MapperChoiceRow(title: turnOffTitle(answer), icon: "power", identifier: "turn-off") { turnOff(answer) }
                .disabled(isTurningOff)
            moreChoicesRow
        }
    }

    /// The pack that a key's action came from. Nil for the person's own rule.
    private func origin(of answer: KeyAnswer) -> String? {
        switch answer.source {
        case let .rule(id):
            kanataViewModel?.customRules.first { $0.id == id }?.packSource.flatMap { PackRegistry.pack(id: $0)?.name }
        case let .collection(id):
            packName(for: id)
        }
    }

    /// The name people know it by: the pack that runs these rules, if one does.
    private func packName(for collectionID: UUID) -> String? {
        let on = PackRegistry.starterKit.filter { installedPackIDs.contains($0.id) && $0.managedCollectionIDs.contains(collectionID) }
        return (on.first { $0.associatedCollectionID != collectionID }
            ?? PackRegistry.starterKit.first { $0.associatedCollectionID == collectionID })?.name
            ?? kanataViewModel?.ruleCollections.first { $0.id == collectionID }?.name
    }

    private func turnOffTitle(_ answer: KeyAnswer) -> String {
        guard case let .collection(id) = answer.reach, let name = packName(for: id) else { return String(localized: "Turn off") }
        return String(localized: "Turn off \(name)")
    }

    // MARK: - Steps

    func go(to step: MapperStep) {
        guard step != mapperStep else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { mapperStep = step }
    }

    /// Every control, showing what is saved rather than a change that was not finished.
    private func openMoreChoices() {
        showWhatIsSaved()
        go(to: .moreChoices)
    }

    /// The first view is about the key everywhere, so a choice of app or keyboard ends here.
    func leaveMoreChoices() {
        let keyCode = viewModel.inputKeyCode
        Task {
            await viewModel.finishRecordings()
            guard viewModel.inputKeyCode == keyCode, mapperStep == .moreChoices else { return }
            showWhatIsSaved()
            go(to: .start)
        }
    }

    private func start(_ ask: KeyChange.Ask) {
        guard let key = selectedKeyName, !isTurningOff else { return }
        selectBehavior(.tap)
        viewModel.startChange(ask, of: keyAnswer, key: key, layer: mapperLayer)
        guard ask == .app, viewModel.change != nil else { return }
        outputPickerStartPage = .launchApps
        isSystemActionPickerOpen = true
    }

    private func change(_ trigger: KeyAnswer.Trigger) {
        switch trigger {
        case .tap: start(.key)
        case .hold: start(.hold)
        case let .repeatedTap(count):
            openMoreChoices()
            selectBehavior(.multiTap(count))
        case .withShift, .withControl:
            openMoreChoices()
            selectedBehaviorSlot = .shift
        }
    }

    func finish(_ change: KeyChange, doing action: String) {
        isSystemActionPickerOpen = false
        Task { await viewModel.finish(change, doing: KanataBehaviorRenderer.parseActionString(action)) }
    }

    /// While waiting, a click on the on-screen keyboard answers instead of selecting another key.
    func answerWaiting(withClicked key: String) -> Bool {
        guard let change = viewModel.change, change.listens, !key.isEmpty else { return false }
        finish(change, doing: key)
        onKeySelected?(viewModel.inputKeyCode)
        return true
    }

    private func turnOff(_ answer: KeyAnswer) {
        guard !isTurningOff, let manager = kanataViewModel?.underlyingManager,
              let key = selectedKeyName else { return }
        let keyCode = viewModel.inputKeyCode
        let layer = mapperLayer
        let name = if case let .collection(id) = answer.reach { packName(for: id) } else { nil as String? }
        let done = name.map { String(localized: "\($0) is off") } ?? String(localized: "Turned off")
        isTurningOff = true
        viewModel.dismissStatus()
        viewModel.undoLastRemap = nil
        Task {
            defer { isTurningOff = false }
            let outcome = await manager.rulesManager.turnOffKey(key, layer: layer, expecting: answer)
            manager.refreshRuleMappings()
            let isStillSelected = selectedKeyName == key && mapperLayer == layer
            if isStillSelected { viewModel.reloadStoredBehavior(kanataManager: manager) }
            switch outcome {
            case let .turnedOff(undo?) where keyCode != nil:
                if let keyCode { onRemapApplied?(keyCode, layer.kanataName, undo, viewModel) }
                if isStillSelected { viewModel.showLastingStatus(done) }
            case .turnedOff:
                if isStillSelected { viewModel.showTransientStatus(done) }
            case .cancelled:
                break
            case .changed where isStillSelected:
                viewModel.statusMessage = String(localized: "This key changed while you were looking. Check it and try again.")
                viewModel.statusIsError = true
            case .failed where isStillSelected:
                viewModel.statusMessage = String(localized: "Could not turn it off. Nothing was changed.")
                viewModel.statusIsError = true
            case .changed, .failed:
                AppLogger.shared.log("🚫 [OverlayMapper] Turn off did not finish, and another key is selected now")
            }
        }
    }
}

/// One thing a key can be set to do.
private struct MapperChoiceRow: View {
    let title: String
    let icon: String
    let identifier: String
    var isQuiet = false
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(isQuiet ? .secondary : .primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(isHovering ? 0.06 : 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .accessibilityIdentifier("overlay-mapper-first-\(identifier)")
        }
    }
}

private struct MapperSmallKeycap: View {
    let label: String
    var isWaiting = false

    var body: some View {
        Text(label)
            .font(.system(size: label.count > 2 ? 11 : 15, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(isWaiting ? Color.accentColor : Color.white)
            .padding(.horizontal, 6)
            .frame(minWidth: 34, minHeight: 34)
            .background {
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                if isWaiting {
                    shape.strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                } else {
                    shape.fill(Color(white: 0.11)).overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                }
            }
            .fixedSize()
    }
}
