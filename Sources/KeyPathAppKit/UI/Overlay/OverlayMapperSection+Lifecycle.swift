import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

extension OverlayMapperSection {
    /// Load the editor and let it save. Waits until nothing stands in its place.
    private func connect() {
        guard !shouldShowHealthGate, let kanataViewModel else { return }
        isConnected = true
        viewModel.configure(kanataManager: kanataViewModel.underlyingManager)
        viewModel.setLayer(editingLayer)
        let remapApplied = onRemapApplied
        let mapper = viewModel
        mapper.onRemapApplied = { [weak mapper] keyCode, layer, undo in
            guard let mapper else { return }
            remapApplied?(keyCode, layer, undo, mapper)
        }
        if let pending = MapperDrawerSelectionRequest.take() {
            applyDrawerKeySelection(pending)
            onKeySelected?(viewModel.inputKeyCode)
            updateConfiguredBehaviorSlots()
            return
        }
        let defaultKeyCode: UInt16 = 0
        let layerInfo = layerKeyMap[defaultKeyCode]
        let inputLabel = "a"
        let outputLabel = layerInfo?.displayLabel ?? "a"
        viewModel.setInputFromKeyClick(
            keyCode: defaultKeyCode,
            inputLabel: inputLabel,
            outputLabel: outputLabel,
            appIdentifier: layerInfo?.appLaunchIdentifier,
            systemActionIdentifier: layerInfo?.systemActionIdentifier,
            urlIdentifier: layerInfo?.urlIdentifier
        )
        viewModel.loadBehaviorFromExistingRule(kanataManager: kanataViewModel.underlyingManager)
        onKeySelected?(viewModel.inputKeyCode)
        updateConfiguredBehaviorSlots()
    }

    var bodyView: some View {
        let base = VStack(spacing: 8) {
            if shouldShowHealthGate {
                healthGateContent
            } else {
                mapperContent
            }
        }

        let withAppear = base.onAppear {
            refreshInstalledPacks()
            connect()
        }
        // The drawer may have opened, or a key been chosen, while KeyPath was off or starting.
        .onChange(of: shouldShowHealthGate) { _, isGated in
            // There is no way to cancel a capture that is out of sight.
            guard !isGated else { return viewModel.stopKeyCapture() }
            if !isConnected {
                connect()
            } else if let pending = MapperDrawerSelectionRequest.take() {
                applyDrawerKeySelection(pending)
            }
        }

        let withPackChanges = withAppear.onReceive(
            NotificationCenter.default.publisher(for: .installedPacksChanged)
                .merge(with: NotificationCenter.default.publisher(for: .ruleCollectionsChanged))
        ) { _ in
            refreshInstalledPacks()
        }

        let withDisappear = withPackChanges.onDisappear {
            viewModel.stopKeyCapture()
        }

        // The wizard hides the keyboard without closing it. Its keys are not answers to the Mapper.
        let withWizard = withDisappear.onReceive(NotificationCenter.default.publisher(for: .wizardOpened)) { _ in
            if viewModel.isRecordingAnything { viewModel.stopKeyCapture() }
        }

        let withExit = withWizard.onExitCommand {
            if isAnyRecordingActive {
                cancelAllRecording()
            }
            viewModel.cancelChange()
        }

        let withInputChange = withExit.onChange(of: viewModel.inputKeyCode) { _, newKeyCode in
            onKeySelected?(newKeyCode)
            selectedBehaviorSlot = .tap
            selectedTapOutputMode = .default
            selectedTapCount = 1
            updateConfiguredBehaviorSlots()
        }

        let withLayerChange = withInputChange.onChange(of: editingLayer) { _, layer in
            viewModel.stopKeyCapture()
            viewModel.setLayer(layer)
            refreshFromLayerMap(viewModel.inputKeyCode.flatMap { layerKeyMap[$0] }, allowUnmapped: true)
        }

        let withDrawerSelection = withLayerChange.onReceive(
            NotificationCenter.default.publisher(for: .mapperDrawerKeySelected)
        ) { notification in
            handleDrawerKeySelection(notification)
        }

        let withOpenAppConditionPicker = withDrawerSelection.onReceive(
            NotificationCenter.default.publisher(for: .openMapperAppConditionPicker)
        ) { _ in
            guard !shouldShowHealthGate else { return }
            go(to: .moreChoices)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isAppConditionPickerOpen = true
            }
        }

        let withSetAppCondition = withOpenAppConditionPicker.onReceive(
            NotificationCenter.default.publisher(for: .mapperSetAppCondition)
        ) { notification in
            handleSetAppCondition(notification)
        }

        // Output and shifted-output capture are saved by finalizeCapture().
        // Saving again when their recording flag changes races the same rule creation.
        // Hold and multi-tap save on a finished capture only. Watching their recording
        // flags instead saved cancelled captures and missed Triple Tap.
        let withBehaviorAutoSave = withSetAppCondition.onChange(of: viewModel.committedBehaviorCaptures) { _, _ in
            guard !shouldShowHealthGate else { return }
            // An app-only rule holds a replacement and nothing else.
            guard viewModel.selectedAppCondition == nil else {
                viewModel.statusMessage = MapperViewModel.addedBehaviorScopeRefusal
                viewModel.statusIsError = true
                return
            }
            autosaveCurrentMapping(keepingStoredTap: true)
        }

        let withDraftCancel = withBehaviorAutoSave.onChange(of: isRecordingForCurrentSlot) { wasRecording, isRecording in
            guard wasRecording, !isRecording, !isSystemActionPickerOpen else { return }
            discardEmptyDraft()
        }

        let withPickerClose = withDraftCancel.onChange(of: isSystemActionPickerOpen) { _, isOpen in
            guard !isOpen else { return }
            // Closed without choosing an app.
            if viewModel.change?.ask == .app { viewModel.cancelChange() }
            guard !isRecordingForCurrentSlot else { return }
            discardEmptyDraft()
        }

        let withOutputChange = withPickerClose.onChange(of: viewModel.outputLabel) { _, _ in
            updateConfiguredBehaviorSlots()
        }

        let withShiftedOutputChange = withOutputChange.onChange(of: viewModel.shiftedOutputLabel) { _, _ in
            updateConfiguredBehaviorSlots()
        }

        let withHoldChange = withShiftedOutputChange.onChange(of: viewModel.holdAction) { _, _ in
            updateConfiguredBehaviorSlots()
        }

        let withDoubleTapChange = withHoldChange.onChange(of: viewModel.doubleTapAction) { _, _ in
            updateConfiguredBehaviorSlots()
        }

        let withTapDanceChange = withDoubleTapChange.onChange(of: viewModel.tapDanceSteps.map(\.action)) { _, _ in
            updateConfiguredBehaviorSlots()
        }

        let withAppChange = withTapDanceChange.onChange(of: viewModel.selectedApp?.name) { _, _ in
            updateConfiguredBehaviorSlots()
        }

        let withSystemChange = withAppChange.onChange(of: viewModel.selectedSystemAction?.id) { _, _ in
            updateConfiguredBehaviorSlots()
        }

        let withShiftAvailability = withSystemChange.onChange(of: viewModel.canUseShiftedOutput) { _, canUse in
            if !canUse {
                if selectedTapOutputMode == .shifted {
                    selectedTapOutputMode = .default
                }
                if selectedBehaviorSlot == .shift {
                    selectedBehaviorSlot = .tap
                }
            }
        }

        let withSlotChange = withShiftAvailability.onChange(of: selectedBehaviorSlot) { _, newSlot in
            selectedTapOutputMode = newSlot == .shift ? .shifted : .default
            if newSlot != .tap { selectedTapCount = 1 }
            playBehaviorAnimation(for: newSlot)
        }

        let withTapModeChange = withSlotChange.onChange(of: selectedTapOutputMode) { _, newMode in
            if newMode == .shifted, viewModel.isRecordingOutput {
                viewModel.stopRecording()
            } else if newMode == .default, viewModel.isRecordingShiftedOutput {
                viewModel.stopRecording()
            }
        }

        let withTapCountChange = withTapModeChange.onChange(of: selectedTapCount) { _, newCount in
            if newCount > 1 {
                playBehaviorAnimation(for: .tap)
            }
        }

        let withResetDialog = withTapCountChange.confirmationDialog(
            "Clear Mapping",
            isPresented: $showingResetDialog,
            titleVisibility: .visible
        ) {
            if selectedBehaviorSlot != .tap, currentSlotIsConfigured {
                Button("Clear \(selectedBehaviorSlot.label) Only") {
                    clearCurrentSlot()
                }
                .accessibilityIdentifier("overlay-mapper-reset-slot-button")
            }

            Button("Clear All for \"\(viewModel.inputLabel.uppercased())\"") {
                clearAllBehaviorsForCurrentKey()
            }
            .accessibilityIdentifier("overlay-mapper-reset-key-button")

            Button("Clear All Custom Mappings", role: .destructive) {
                performResetAll()
            }
            .accessibilityIdentifier("overlay-mapper-reset-all-button")

            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("overlay-mapper-reset-cancel-button")
        } message: {
            if selectedBehaviorSlot != .tap, currentSlotIsConfigured {
                Text("What would you like to clear?")
            } else {
                Text("Choose what to clear for \"\(viewModel.inputLabel.uppercased())\"")
            }
        }

        let withHoldLayerConfirmation = withResetDialog.sheet(item: $pendingHoldLayerRemap) { assignment in
            holdLayerReplacementSheet(assignment)
        }
        let selectedKeyInfo: LayerKeyInfo? = viewModel.inputKeyCode.flatMap { layerKeyMap[$0] }
        let withLayerMapRefresh = withHoldLayerConfirmation.onChange(of: selectedKeyInfo) { _, newInfo in
            // The map is for the layer on screen and for every app. A rule opened from Rules may be for neither.
            guard viewModel.selectedAppCondition == nil, isShowingLayerOnScreen else { return }
            refreshFromLayerMap(newInfo)
        }

        let withURLSheet = withLayerMapRefresh.sheet(isPresented: $viewModel.showingURLDialog) {
            URLInputDialog(
                urlText: $viewModel.urlInputText,
                onSubmit: {
                    viewModel.submitURL()
                    if !viewModel.showingURLDialog { selectBehavior(viewModel.outputPickerTarget) }
                },
                onCancel: { viewModel.showingURLDialog = false }
            )
        }

        let withScriptPermission = withURLSheet.sheet(item: $viewModel.scriptAwaitingPermission) { script in
            ScriptEnableConfirmationView(
                onAllow: {
                    viewModel.scriptAwaitingPermission = nil
                    applyScript(script)
                },
                onCancel: { viewModel.scriptAwaitingPermission = nil }
            )
        }

        return withScriptPermission.sheet(isPresented: $showingAppPickerSheet) {
            let vm = viewModel
            AppConditionPickerSheet(
                onSelect: { condition in
                    vm.selectedAppCondition = condition
                },
                onBrowse: {
                    pickAppForCondition()
                }
            )
        }
    }

    private func refreshInstalledPacks() {
        Task {
            installedPackIDs = await InstalledPackTracker.shared.packsOn()
        }
    }

    private func autosaveCurrentMapping(keepingStoredTap: Bool = false) {
        guard let manager = kanataViewModel?.underlyingManager else { return }
        Task {
            await viewModel.save(kanataManager: manager, keepingStoredTap: keepingStoredTap)
            updateConfiguredBehaviorSlots()
        }
    }

    private func handleDrawerKeySelection(_ notification: Notification) {
        if let selection = MapperDrawerSelectionRequest.receive(
            notification.userInfo ?? [:], isReady: !shouldShowHealthGate
        ) {
            applyDrawerKeySelection(selection)
        }
    }

    private func applyDrawerKeySelection(_ userInfo: [AnyHashable: Any]) {
        guard !shouldShowHealthGate else { return }
        guard let inputKey = userInfo["inputKey"] as? String,
              let outputKey = userInfo["outputKey"] as? String
        else { return }

        let isClick = userInfo[MapperDrawerSelectionRequest.isClick] as? Bool == true
        if isClick, answerWaiting(withClicked: inputKey) { return }
        viewModel.cancelChange()

        let keyCode = userInfo["keyCode"] as? UInt16
        let isAppRule = userInfo["appBundleId"] != nil
        // Clicking the same key again leaves every control where it is.
        if isAppRule {
            go(to: .moreChoices)
        } else if !isClick || keyCode != viewModel.inputKeyCode {
            go(to: .start)
        }
        // A rule for one app is always on Base.
        viewModel.setLayer(isAppRule ? "base" : userInfo["layer"] as? String ?? editingLayer)
        let appId = userInfo["appIdentifier"] as? String
        let systemId = userInfo["systemActionIdentifier"] as? String
        let urlId = userInfo["urlIdentifier"] as? String
        let shiftedOutputKey = userInfo["shiftedOutputKey"] as? String
        let displayLabel = userInfo["displayLabel"] as? String

        viewModel.setInputFromKeyClick(
            keyCode: keyCode,
            inputLabel: inputKey,
            outputLabel: outputKey,
            appIdentifier: appId,
            systemActionIdentifier: systemId,
            urlIdentifier: urlId,
            shiftedOutputKey: shiftedOutputKey
        )

        if let displayLabel, displayLabel != outputKey {
            viewModel.outputLabel = viewModel.formatKeyForDisplay(displayLabel)
        }
        selectedTapOutputMode = shiftedOutputKey == nil ? .default : .shifted

        // An app's rule only replaces the key. The hold of the rule for every app is not part of it.
        if !isAppRule, let manager = kanataViewModel?.underlyingManager {
            viewModel.loadBehaviorFromExistingRule(kanataManager: manager)
        }

        if let bundleId = userInfo["appBundleId"] as? String,
           let displayName = userInfo["appDisplayName"] as? String
        {
            viewModel.showAppRule(
                KanataBehaviorRenderer.parseActionString(outputKey),
                for: AppConditionInfo(bundleIdentifier: bundleId, displayName: displayName, icon: appIcon(bundleIdentifier: bundleId))
            )
        }
    }

    private func handleSetAppCondition(_ notification: Notification) {
        guard !shouldShowHealthGate else { return }
        guard let bundleId = notification.userInfo?["bundleId"] as? String,
              let displayName = notification.userInfo?["displayName"] as? String
        else { return }

        viewModel.setLayer("base")
        viewModel.selectedAppCondition = AppConditionInfo(
            bundleIdentifier: bundleId,
            displayName: displayName,
            icon: appIcon(bundleIdentifier: bundleId)
        )
        viewModel.resetForNewMapping()
        go(to: .moreChoices)
    }

    private func appIcon(bundleIdentifier: String) -> NSImage {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            icon.size = NSSize(width: 24, height: 24)
            return icon
        }
        return NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
    }

    private var isShowingLayerOnScreen: Bool {
        viewModel.currentLayer.lowercased() == editingLayer.lowercased()
    }

    /// Show what is saved for this key everywhere, and nothing left over from a change.
    func showWhatIsSaved() {
        guard let manager = kanataViewModel?.underlyingManager, let key = selectedKeyName else { return }
        let answer = keyAnswer
        if answer != nil, isShowingLayerOnScreen, let keyCode = viewModel.inputKeyCode {
            refreshFromLayerMap(layerKeyMap[keyCode], allowUnmapped: true)
        } else {
            let rule = viewModel.storedRule(kanataManager: manager).flatMap { $0.isEnabled ? $0 : nil }
            viewModel.setInputFromKeyClick(keyCode: viewModel.inputKeyCode, inputLabel: key, outputLabel: rule?.action.outputString ?? key)
        }
        viewModel.reloadStoredBehavior(kanataManager: manager)
        if case .collection = answer?.source { viewModel.showPack(answer) }
    }

    private func refreshFromLayerMap(_ newInfo: LayerKeyInfo?, allowUnmapped: Bool = false) {
        guard let keyCode = viewModel.inputKeyCode, newInfo != nil || allowUnmapped else { return }
        let inputKey = OverlayKeyboardView.keyCodeToKanataName(keyCode)
        let outputKey = newInfo?.outputKey ?? newInfo?.displayLabel ?? inputKey
        guard !outputKey.isEmpty else { return }
        viewModel.setInputFromKeyClick(
            keyCode: keyCode,
            inputLabel: inputKey,
            outputLabel: outputKey,
            appIdentifier: newInfo?.appLaunchIdentifier,
            systemActionIdentifier: newInfo?.systemActionIdentifier,
            urlIdentifier: newInfo?.urlIdentifier
        )
        if let newInfo, !newInfo.displayLabel.isEmpty, newInfo.displayLabel != outputKey {
            viewModel.outputLabel = viewModel.formatKeyForDisplay(newInfo.displayLabel)
        }
        if let manager = kanataViewModel?.underlyingManager {
            viewModel.loadBehaviorFromExistingRule(kanataManager: manager)
        }
        leaveUnavailableDraft()
    }
}
