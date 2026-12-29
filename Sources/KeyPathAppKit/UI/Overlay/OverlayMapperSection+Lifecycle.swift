import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

extension OverlayMapperSection {
    var bodyView: some View {
        let base = VStack(spacing: 8) {
            if shouldShowHealthGate {
                healthGateContent
            } else {
                mapperContent
            }
        }

        let withAppear = base.onChange(of: shouldShowHealthGate, initial: true) { _, blocked in
            refreshInstalledPacks()
            guard !blocked, let kanataViewModel else {
                viewModel.discardRecording()
                isSystemActionPickerOpen = false
                pendingHoldLayerRemap = nil
                return
            }
            let alreadyConfigured = viewModel.kanataManager != nil
            viewModel.configure(kanataManager: kanataViewModel.underlyingManager)
            viewModel.setLayer(editingLayer)
            let remapApplied = onRemapApplied
            let mapper = viewModel
            mapper.onRemapApplied = { [weak mapper] keyCode, layer, undo in
                guard let mapper else { return }
                remapApplied?(keyCode, layer, undo, mapper)
            }
            if let pending = MapperDrawerSelectionRequest.shared.take() {
                applyDrawerKeySelection(pending)
                onKeySelected?(viewModel.assignmentKeyCode)
                updateConfiguredBehaviorSlots()
                return
            }
            if alreadyConfigured {
                onKeySelected?(viewModel.assignmentKeyCode)
                updateConfiguredBehaviorSlots()
                return
            }
            viewModel.presetRuleID = nil
            let defaultKeyCode: UInt16 = 0
            let layerInfo = layerKeyMap[defaultKeyCode]
            let inputLabel = "a"
            let outputLabel = layerInfo?.outputKey ?? layerInfo?.displayLabel ?? "a"
            viewModel.setInputFromKeyClick(
                keyCode: defaultKeyCode,
                inputLabel: inputLabel,
                outputLabel: outputLabel,
                appIdentifier: layerInfo?.appLaunchIdentifier,
                systemActionIdentifier: layerInfo?.systemActionIdentifier,
                urlIdentifier: layerInfo?.urlIdentifier
            )
            applyAppScope(layerInfo)
            viewModel.loadBehaviorFromExistingRule(kanataManager: kanataViewModel.underlyingManager)
            onKeySelected?(viewModel.assignmentKeyCode)
            updateConfiguredBehaviorSlots()
        }

        let withPackChanges = withAppear.onReceive(
            NotificationCenter.default.publisher(for: .installedPacksChanged)
        ) { _ in
            refreshInstalledPacks()
        }

        let withDisappear = withPackChanges.onDisappear {
            viewModel.stopKeyCapture()
        }

        let withExit = withDisappear.onExitCommand {
            if isAnyRecordingActive {
                cancelAllRecording()
            }
        }

        let withInputChange = withExit.onChange(of: viewModel.assignmentKeyCode) { _, newKeyCode in
            onKeySelected?(newKeyCode)
            selectedBehaviorSlot = .tap
            selectedTapOutputMode = .default
            selectedTapCount = 1
            updateConfiguredBehaviorSlots()
        }

        let withLayerChange = withInputChange.onChange(of: editingLayer) { _, layer in
            guard layer.caseInsensitiveCompare(viewModel.currentLayer) != .orderedSame else { return }
            viewModel.stopKeyCapture()
            viewModel.setLayer(layer)
            refreshFromLayerMap(viewModel.inputKeyCode.flatMap { layerKeyMap[$0] })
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
            showingEditor = true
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
            guard !shouldShowHealthGate, viewModel.behaviorCaptureIsCurrent else { return }
            // An app-only rule holds a replacement and nothing else.
            guard viewModel.selectedAppCondition == nil else {
                viewModel.statusMessage = MapperViewModel.addedBehaviorScopeRefusal
                viewModel.statusIsError = true
                return
            }
            autosaveBehavior()
        }

        let withDraftCancel = withBehaviorAutoSave.onChange(of: isRecordingForCurrentSlot) { wasRecording, isRecording in
            guard wasRecording, !isRecording, !isSystemActionPickerOpen else { return }
            discardEmptyDraft()
        }

        let withPickerClose = withDraftCancel.onChange(of: isSystemActionPickerOpen) { _, isOpen in
            guard !isOpen, !isRecordingForCurrentSlot else { return }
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
            if let resetSlot {
                Button("Clear \(resetSlot.label) Only") {
                    guard resetEditor == viewModel.editorIdentity, resetSlot == self.resetSlot else { return }
                    clearCurrentSlot()
                }
                .accessibilityIdentifier("overlay-mapper-reset-slot-button")
            }

            Button("Clear All for \"\(viewModel.inputLabel.uppercased())\"") {
                guard resetEditor == viewModel.editorIdentity else { return }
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
            if resetSlot != nil {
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
            guard viewModel.acceptsLayerRefresh, viewModel.currentLayer.caseInsensitiveCompare(editingLayer) == .orderedSame,
                  viewModel.selectedAppCondition == nil, viewModel.selectedDeviceCondition == nil else { return }
            // The effective layer can be empty while loading and never includes
            // a disabled rule explicitly opened from Rules.
            if kanataViewModel?.customRules.contains(where: { viewModel.keepsPresetDuringRefresh($0, overrideBundleID: newInfo?.overrideBundleID) }) == true { return }
            refreshFromLayerMap(newInfo)
        }

        let withURLSheet = withLayerMapRefresh.sheet(isPresented: $viewModel.showingURLDialog) {
            URLInputDialog(
                urlText: $viewModel.urlInputText,
                onSubmit: {
                    viewModel.submitURL()
                    if !viewModel.showingURLDialog { selectBehavior(viewModel.outputPickerTarget) }
                },
                onCancel: {
                    viewModel.showingURLDialog = false
                    discardEmptyDraft()
                }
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
                    vm.selectAppScope(condition)
                },
                onBrowse: {
                    pickAppForCondition()
                }
            )
        }
    }

    private func refreshInstalledPacks() {
        Task {
            let records = await InstalledPackTracker.shared.allInstalled()
            installedPackIDs = Set(records.map(\.packID))
        }
    }

    private func autosaveBehavior() {
        guard let manager = kanataViewModel?.underlyingManager else { return }
        let save = viewModel.queueBehaviorSave(kanataManager: manager)
        Task {
            await save.value
            updateConfiguredBehaviorSlots()
        }
    }

    private func handleDrawerKeySelection(_ notification: Notification) {
        guard !shouldShowHealthGate, kanataViewModel != nil else {
            MapperDrawerSelectionRequest.shared.pending = notification.userInfo as? [String: Any]
            return
        }
        MapperDrawerSelectionRequest.shared.pending = nil
        applyDrawerKeySelection(notification.userInfo ?? [:])
    }

    private func applyDrawerKeySelection(_ userInfo: [AnyHashable: Any]) {
        guard !shouldShowHealthGate, viewModel.acceptsDrawerPreset(userInfo) else { return }
        let keyCode = userInfo["keyCode"] as? UInt16
        guard let inputKey = userInfo["inputKey"] as? String,
              let outputKey = userInfo["outputKey"] as? String
        else { return }

        if isAnyRecordingActive { cancelAllRecording() }
        let layer = userInfo["layer"] as? String ?? editingLayer
        viewModel.selectDrawerLayer(layer, display: onSelectEditingLayer)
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

        viewModel.presetRuleID = userInfo["ruleID"] as? UUID
        if let displayLabel, displayLabel != outputKey {
            viewModel.outputLabel = viewModel.formatKeyForDisplay(displayLabel)
        }
        showingEditor = false
        isAppConditionPickerOpen = false
        isSystemActionPickerOpen = false
        showMultiTapSlideOver = false
        selectedBehaviorSlot = .tap
        selectedTapCount = 1
        selectedTapOutputMode = .default

        if let bundleId = userInfo["appBundleId"] as? String,
           let displayName = userInfo["appDisplayName"] as? String
        {
            viewModel.selectedAppCondition = AppConditionInfo(
                bundleIdentifier: bundleId,
                displayName: displayName,
                icon: appIcon(bundleIdentifier: bundleId)
            )
        }
        viewModel.appScopeInferred = userInfo["inferredApp"] as? Bool == true
        viewModel.appPresetOverride = userInfo["appOverride"] as? AppKeyOverride
        onKeySelected?(viewModel.assignmentKeyCode)
        if let manager = kanataViewModel?.underlyingManager {
            viewModel.loadBehaviorFromExistingRule(kanataManager: manager)
        }
    }

    private func handleSetAppCondition(_ notification: Notification) {
        guard !shouldShowHealthGate else { return }
        guard let bundleId = notification.userInfo?["bundleId"] as? String,
              let displayName = notification.userInfo?["displayName"] as? String
        else { return }

        viewModel.selectedAppCondition = AppConditionInfo(
            bundleIdentifier: bundleId,
            displayName: displayName,
            icon: appIcon(bundleIdentifier: bundleId)
        )
        showingEditor = true
        viewModel.resetForNewMapping()
    }

    private func appIcon(bundleIdentifier: String) -> NSImage {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            icon.size = NSSize(width: 24, height: 24)
            return icon
        }
        return NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
    }

    private func applyAppScope(_ info: LayerKeyInfo?) {
        guard let bundle = info?.overrideBundleID else { return }
        viewModel.selectedAppCondition = AppConditionInfo(bundleIdentifier: bundle, displayName: info?.overrideAppName ?? bundle, icon: appIcon(bundleIdentifier: bundle))
        viewModel.appScopeInferred = true
        viewModel.appPresetOverride = info?.appOverride
    }

    private func refreshFromLayerMap(_ newInfo: LayerKeyInfo?) {
        // Turning off the last rule can remove the key from the map entirely.
        let keyCode = viewModel.inputKeyCode
        guard let inputKey = viewModel.layerRefreshInput else { return }
        let usePhysicalMap = viewModel.layerAssignmentInput != nil
        let newInfo = usePhysicalMap ? newInfo : nil
        let saved = kanataViewModel.flatMap { viewModel.storedRule(kanataManager: $0.underlyingManager) }
        let outputKey = newInfo?.outputKey ?? newInfo?.displayLabel ?? saved?.action.outputString ?? inputKey
        guard !outputKey.isEmpty else { return }
        viewModel.setInputFromKeyClick(
            keyCode: keyCode,
            inputLabel: inputKey,
            outputLabel: outputKey,
            appIdentifier: newInfo?.appLaunchIdentifier,
            systemActionIdentifier: newInfo?.systemActionIdentifier,
            urlIdentifier: newInfo?.urlIdentifier
        )
        applyAppScope(newInfo)
        if let newInfo, !newInfo.displayLabel.isEmpty, newInfo.displayLabel != outputKey {
            viewModel.outputLabel = viewModel.formatKeyForDisplay(newInfo.displayLabel)
        }
        if let manager = kanataViewModel?.underlyingManager {
            viewModel.loadBehaviorFromExistingRule(kanataManager: manager)
        }
        leaveUnavailableDraft()
    }
}
