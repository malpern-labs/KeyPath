import KeyPathCore
import KeyPathRulesCore
import SwiftUI

extension LiveKeyboardOverlayView {
    // MARK: - Overlay Content

    func overlayContent(
        fadeAmount: CGFloat,
        headerHeight: CGFloat,
        inspectorVisible: Bool,
        inspectorReveal: CGFloat,
        inspectorPanelWidth: CGFloat,
        inspectorTotalWidth: CGFloat,
        inspectorLeadingGap: CGFloat,
        inspectorDebugEnabled: Bool,
        fixedKeyboardWidth: CGFloat?,
        fixedKeyboardHeight: CGFloat?,
        headerBottomSpacing: CGFloat,
        keyboardPadding: CGFloat,
        keyboardTrailingPadding: CGFloat,
        allowKeyboardDrag: Bool
    ) -> some View {
        let isEditingLayer = uiState.isInspectorOpen && inspectorSection == .mapper && !isSettingsShelfActive
        return VStack(spacing: 0) {
            OverlayDragHeader(
                isDark: isDark,
                fadeAmount: fadeAmount,
                height: headerHeight,
                inspectorWidth: inspectorTotalWidth,
                reduceTransparency: reduceTransparency,
                isInspectorOpen: uiState.isInspectorOpen,
                isDragging: $dragState.isHeaderDragging,
                isHoveringButton: $isHoveringHeaderButton,
                inputModeIndicator: inputSourceDetector.modeIndicator,
                currentLayerName: viewModel.currentLayerName,
                isLauncherMode: viewModel.isLauncherModeActive || (uiState.isInspectorOpen && inspectorSection == .launchers),
                isKanataConnected: viewModel.isKanataConnected,
                healthIndicatorState: uiState.healthIndicatorState,
                isPausedByMacOS: kanataViewModel?.isPausedByMacOS == true,
                drawerButtonHighlighted: uiState.drawerButtonHighlighted,
                layoutHasDrawerButtons: activeLayout.hasDrawerButtons,
                onClose: { onClose?() },
                onToggleInspector: { onToggleInspector?() },
                onHealthTap: { onHealthIndicatorTap?() },
                connectedKeyboards: autoDetectController.connectedKeyboards,
                activeKeyboardID: autoDetectController.activeKeyboardID,
                onKeyboardSelected: { keyboardID in
                    autoDetectController.selectKeyboard(keyboardID)
                },
                onLayerSelected: { layer in
                    if isEditingLayer {
                        viewModel.selectEditingLayer(layer)
                    } else {
                        Task { _ = await kanataViewModel?.changeLayer(layer) }
                    }
                },
                onCreateLayer: { layerName in
                    Task {
                        guard let created = await kanataViewModel?.underlyingManager.rulesManager.createLayer(layerName)
                        else { return }
                        if viewModel.editingLayerName != nil {
                            viewModel.selectEditingLayer(created)
                        } else if !isEditingLayer {
                            _ = await kanataViewModel?.changeLayer(created)
                        }
                    }
                },
                onDeleteLayer: { layerName in
                    Task {
                        if viewModel.editingLayerName?.lowercased() == layerName.lowercased() {
                            viewModel.selectEditingLayer("base")
                        }
                        if kanataViewModel?.currentLayerName.lowercased() == layerName.lowercased() {
                            _ = await kanataViewModel?.changeLayer("base")
                        }
                        await kanataViewModel?.underlyingManager.rulesManager.removeLayer(layerName)
                    }
                }
            )
            .environment(\.overlayLayerShortcutsEnabled, isEditingLayer)
            .frame(maxWidth: .infinity)

            overlayMainContent(
                fadeAmount: fadeAmount,
                inspectorVisible: inspectorVisible,
                inspectorReveal: inspectorReveal,
                inspectorPanelWidth: inspectorPanelWidth,
                inspectorTotalWidth: inspectorTotalWidth,
                inspectorLeadingGap: inspectorLeadingGap,
                inspectorDebugEnabled: inspectorDebugEnabled,
                fixedKeyboardWidth: fixedKeyboardWidth,
                fixedKeyboardHeight: fixedKeyboardHeight,
                headerBottomSpacing: headerBottomSpacing,
                keyboardPadding: keyboardPadding,
                keyboardTrailingPadding: keyboardTrailingPadding,
                allowKeyboardDrag: allowKeyboardDrag,
                inspectorSection: inspectorSection
            )
        }
        .background {
            let hasSelection = isEditingLayer && viewModel.selectedKeyCode != nil
            OverlayAssignmentMenuBridge { hasSelection ? selectedAssignmentCommands() : nil }
                .allowsHitTesting(false)
        }
        .environment(\.overlayAssignmentCommands, isEditingLayer ? assignmentCommands(layer: RuleCollectionLayer(kanataName: viewModel.currentLayerName)) : nil)
        .overlay(alignment: .topLeading) {
            if isEditingLayer, let message = assignmentFeedback ?? assignmentSwapSource.map({
                String(localized: "Choose a key to swap with \($0.label.uppercased()) on \(viewModel.currentLayerName.capitalized). Esc cancels.")
            }) {
                Text(message)
                    .font(.caption)
                    .padding(5)
                    .background(.regularMaterial)
                    .allowsHitTesting(false)
            }
        }
        .onExitCommand {
            assignmentSwapSource = nil
            assignmentFeedback = nil
        }
        .onChange(of: viewModel.currentLayerName) { _, _ in
            assignmentSwapSource = nil
            assignmentFeedback = nil
        }
        .onChange(of: isEditingLayer, initial: true) { _, editing in
            assignmentSwapSource = nil
            assignmentFeedback = nil
            let layer = viewModel.currentLayerName
            // Customizations to a temporary layer belong to the tree editor.
            let editableLayer = SequenceDefinition.isPathLayer(layer) ? "base" : layer
            viewModel.selectEditingLayer(editing ? editableLayer : nil)
        }
    }

    // MARK: - Main Content

    func overlayMainContent(
        fadeAmount: CGFloat,
        inspectorVisible: Bool,
        inspectorReveal: CGFloat,
        inspectorPanelWidth: CGFloat,
        inspectorTotalWidth: CGFloat,
        inspectorLeadingGap: CGFloat,
        inspectorDebugEnabled: Bool,
        fixedKeyboardWidth: CGFloat?,
        fixedKeyboardHeight: CGFloat?,
        headerBottomSpacing: CGFloat,
        keyboardPadding: CGFloat,
        keyboardTrailingPadding: CGFloat,
        allowKeyboardDrag: Bool,
        inspectorSection: InspectorSection
    ) -> some View {
        ZStack(alignment: .topLeading) {
            if inspectorVisible {
                let reveal = max(0, min(1, inspectorReveal))
                let slideOffset = -(1 - reveal) * inspectorPanelWidth
                let inspectorOpacity: CGFloat = 1
                let inspectorContent = makeInspectorContent(
                    fadeAmount: fadeAmount,
                    inspectorTotalWidth: inspectorTotalWidth,
                    inspectorReveal: reveal,
                    inspectorLeadingGap: inspectorLeadingGap,
                    healthIndicatorState: uiState.healthIndicatorState,
                    onHealthTap: { onHealthIndicatorTap?() },
                    onKeySelected: { keyCode in
                        viewModel.selectedKeyCode = keyCode
                    },
                    onRuleHover: { inputKey in
                        if let key = inputKey {
                            viewModel.hoveredRuleKeyCode = LogicalKeymap.keyCode(forQwertyLabel: key)
                            viewModel.selectedKeyCode = nil
                        } else {
                            viewModel.hoveredRuleKeyCode = nil
                        }
                    }
                )

                InspectorMaskedHost(
                    content: inspectorContent,
                    reveal: reveal,
                    totalWidth: inspectorTotalWidth,
                    leadingGap: inspectorLeadingGap,
                    slideOffset: slideOffset,
                    opacity: inspectorOpacity,
                    debugEnabled: inspectorDebugEnabled
                )
                .frame(width: inspectorTotalWidth, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .top)
                .frame(maxWidth: .infinity, alignment: .topTrailing)
            }

            if inspectorVisible, let kbWidth = fixedKeyboardWidth, let kbHeight = fixedKeyboardHeight {
                Rectangle()
                    .fill(Color(white: isDark ? 0.1 : 0.92))
                    .frame(width: kbWidth, height: kbHeight)
                    .padding(.top, headerBottomSpacing)
                    .padding(.leading, keyboardPadding)
            }

            HStack(alignment: .top, spacing: 0) {
                let keyboardView = OverlayKeyboardView(
                    layout: activeLayout,
                    keymap: activeKeymap,
                    includeKeymapPunctuation: includeKeymapPunctuation,
                    pressedKeyCodes: viewModel.pressedKeyCodes,
                    isDarkMode: isDark,
                    fadeAmount: fadeAmount,
                    currentLayerName: viewModel.currentLayerName,
                    isLoadingLayerMap: viewModel.isLoadingLayerMap,
                    layerKeyMap: viewModel.layerKeyMap,
                    effectivePressedKeyCodes: viewModel.effectivePressedKeyCodes,
                    emphasizedKeyCodes: viewModel.emphasizedKeyCodes,
                    oneShotKeyCodes: viewModel.oneShotHighlightedKeyCodes,
                    capsWordKeyCodes: viewModel.capsWordKeyCodes,
                    holdLabels: viewModel.holdLabels,
                    tapHoldIdleLabels: viewModel.tapHoldIdleLabels,
                    holdActiveKeyCodes: viewModel.holdActiveKeyCodes,
                    customIcons: viewModel.customIcons,
                    onKeyClick: { selectAssignmentKey($0, info: $1) },
                    onKeyDoubleClick: onKeyDoubleClick,
                    onKeyRemap: onKeyRemap,
                    onKeyReset: onKeyReset,
                    resettableInputs: LiveKeyboardOverlayController.resettableInputs(
                        in: kanataViewModel?.customRules ?? [], layer: viewModel.currentLayerName
                    ),
                    selectedKeyCode: viewModel.selectedKeyCode,
                    appliedRemapKeyCode: viewModel.appliedRemapLayer?.lowercased() == viewModel.currentLayerName.lowercased()
                        ? viewModel.appliedRemapKeyCode : nil,
                    hoveredRuleKeyCode: viewModel.hoveredRuleKeyCode,
                    vimHintsActive: kindaVimPackInstalled && VimHintLayer.isCurrentlyRendering,
                    isLauncherMode: viewModel.isLauncherModeActive || (uiState.isInspectorOpen && inspectorSection == .launchers),
                    launcherMappings: viewModel.launcherMappings,
                    isInspectorVisible: inspectorVisible,
                    activeZoneColors: PackZoneResolver.activeZoneColors(
                        installedPackIDs: installedPackIDs,
                        layerName: viewModel.currentLayerName
                    ),
                    activeZoneSubtitles: PackZoneResolver.activeZoneSubtitles(
                        installedPackIDs: installedPackIDs,
                        layerName: viewModel.currentLayerName
                    )
                )
                .environment(viewModel)
                .frame(
                    width: fixedKeyboardWidth,
                    height: fixedKeyboardHeight,
                    alignment: .leading
                )
                .onPreferenceChange(EscKeyLeftInsetPreferenceKey.self) { newValue in
                    escKeyLeftInset = newValue
                }
                .animation(nil, value: fixedKeyboardWidth)

                if allowKeyboardDrag {
                    keyboardView
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                                .onChanged { _ in
                                    if !dragState.isKeyboardDragging, let window = findOverlayWindow() {
                                        dragState.initialFrame = window.frame
                                        dragState.initialMouseLocation = NSEvent.mouseLocation
                                        viewModel.noteInteraction()
                                        dragState.isKeyboardDragging = true
                                    }
                                    updateOverlayCursor(
                                        hovering: isOverlayHovered,
                                        isDragging: true,
                                        allowDragCursor: allowKeyboardDrag
                                    )
                                    let currentMouse = NSEvent.mouseLocation
                                    let deltaX = currentMouse.x - dragState.initialMouseLocation.x
                                    let deltaY = currentMouse.y - dragState.initialMouseLocation.y
                                    moveKeyboardWindow(deltaX: deltaX, deltaY: deltaY)
                                }
                                .onEnded { _ in
                                    dragState.isKeyboardDragging = false
                                    viewModel.noteInteraction()
                                    updateOverlayCursor(
                                        hovering: isOverlayHovered,
                                        isDragging: false,
                                        allowDragCursor: allowKeyboardDrag
                                    )
                                }
                        )
                } else {
                    keyboardView
                }

                Spacer(minLength: 0)
            }
            .padding(.top, headerBottomSpacing)
            .padding(.bottom, keyboardPadding)
            .padding(.leading, keyboardPadding)
            .padding(.trailing, keyboardTrailingPadding)
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(
                        key: OverlayAvailableWidthPreferenceKey.self,
                        value: proxy.size.width
                    )
            }
        )
    }
}
