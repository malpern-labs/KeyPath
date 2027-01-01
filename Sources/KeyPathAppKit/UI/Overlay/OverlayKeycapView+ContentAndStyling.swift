import AppKit
import KeyPathCore
import SwiftUI

extension OverlayKeycapView {
    private var keycapSurface: some View {
        ZStack {
            // Key background with subtle shadow
            // Animated color transition for launcher mode (per-key timing variation)
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(keyBackground)
                .animation(.easeOut(duration: 0.15), value: isPressed)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .shadow(color: shadowColor, radius: shadowRadius, y: shadowOffset)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(keyStroke, lineWidth: strokeWidth)
                )
                .animation(nil, value: isLauncherMode)

            // Home row color accent for Kinesis (different keycap color)

            // Hover highlight outline (shows when drawer is open and hovering)
            if isInspectorVisible, isHovering {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.accentColor, lineWidth: 2 * scale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Selection highlight (shows when key is selected in mapper drawer)
            if isSelected || assignmentCommands?.swapSource == key.keyCode {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.accentColor.opacity(0.8), lineWidth: 2.5 * scale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .shadow(color: Color.accentColor.opacity(0.4), radius: 4 * scale)
            }

            // Rule hover highlight (shows when hovering a rule in the Custom Rules or Launcher tabs)
            // Matches isSelected style for visual consistency
            if isHoveredByRule, !isSelected {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.accentColor.opacity(0.8), lineWidth: 2.5 * scale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .shadow(color: Color.accentColor.opacity(0.4), radius: 4 * scale)
            }

            // A pack just turned on: its keys light once, then settle. Always in the
            // tree so the light can fade; Reduce Motion shows and removes it plainly.
            RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(Color.accentColor.opacity(0.9), lineWidth: 2 * scale)
                .shadow(color: Color.accentColor.opacity(0.6), radius: 6 * scale)
                .opacity(isLitByPack ? 1 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: isLitByPack ? 0.25 : 0.7), value: isLitByPack)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            if showsAppliedRemap {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.green, lineWidth: 2.5 * scale)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            // Glow layers for dark mode backlight effect
            // Glow increases as keyboard fades out for ethereal effect
            // Skip glow when content is Color.clear (floating labels handle glow instead)
            if isDarkMode, hasVisibleContent, atlasPaint == nil {
                keyContent
                    .blur(radius: glowOuterRadius)
                    .opacity(glowOuterOpacity)

                keyContent
                    .blur(radius: glowInnerRadius)
                    .opacity(glowInnerOpacity)
            }

            // Crisp content layer
            keyContent

            // Zone subtitle overlay (e.g., ⌃ under Q for hold modifier)
            // Skip when subtitle is rendered inline as a VStack in centeredContent
            if let subtitle = zoneSubtitle, !isLayerMode, !isLauncherMode,
               !zoneSubtitleRenderedInline, !showsActionLegends,
               !isResolvedHomeRowModHold
            {
                VStack(spacing: 0) {
                    Spacer()
                    Text(subtitle)
                        .font(.system(size: 9 * scale, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .padding(.bottom, 1 * scale)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Custom icon overlay (from push-msg, takes precedence over other content)
            if let iconName = customIcon {
                Image(systemName: iconName)
                    .font(.system(size: 20 * scale, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .shadow(color: .black.opacity(0.3), radius: 1 * scale)
            }

            // Caps lock indicator (only for caps lock key)
            if key.label == "⇪" {
                capsLockIndicator
            }
        }
        .scaleEffect(isPressed ? 0.95 : 1.0)
        .offset(y: isPressed && fadeAmount < 1 ? 0.75 * scale : 0)
        .animation(.spring(response: 0.15, dampingFraction: 0.6), value: isPressed)
        .animation(.easeOut(duration: 0.3), value: fadeAmount)
        .animation(.easeInOut(duration: 0.15), value: isHovering)
        // Choreographed transition for launcher mode (label → color → icon)
        // Near-instant transition: labels instant, icons get 50ms fade
        .onChange(of: isLauncherMode) { _, newValue in
            launcherTransition = newValue ? 1 : 0
            withAnimation(.easeOut(duration: 0.05)) {
                iconVisible = newValue
            }
        }
        // Initialize animation state on appear
        .onAppear {
            launcherTransition = isLauncherMode ? 1 : 0
            iconVisible = isLauncherMode
        }
        .animation(nil, value: currentLayerName)
        .allowsHitTesting(isAutomationClickable)
        // Hover detection (must be before contentShape for hit testing)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            // Show pointer cursor for Touch ID key when drawer is closed (indicates clickable)
            if key.layoutRole == .touchId, !isInspectorVisible {
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
        }
    }

    @ViewBuilder
    private var interactiveKeycap: some View {
        if key.layoutRole == .touchId {
            // A drawer control is a button, not a selectable keyboard key.
            // Keep it outside the tap/drag recognizers: disabling those with
            // GestureMask.none also disables the nested drawer tap recognizer.
            Button {
                onKeyClick?(key, layerKeyInfo)
            } label: {
                keycapSurface
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(keycapAccessibilityId)
        } else {
            selectableKeycap
        }
    }

    private var selectableKeycap: some View {
        keycapSurface
            // Launcher mode (inspector closed): double-click opens edit panel, single-click executes shortcut.
            // onTapGesture(count:2) before count:1 makes SwiftUI delay the single tap to disambiguate.
            .onTapGesture(count: 2) {
                guard isLauncherMode, !isInspectorVisible, key.layoutRole != .touchId,
                      let onKeyDoubleClick else { return }
                onKeyDoubleClick(key, layerKeyInfo)
            }
            .onTapGesture {
                guard isLauncherMode, !isInspectorVisible, key.layoutRole != .touchId,
                      let onKeyClick else { return }
                onKeyClick(key, layerKeyInfo)
            }
            // Inspector open: DragGesture for key selection (coexists with keyboard drag)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { _ in
                        guard key.layoutRole != .touchId, let onKeyClick else { return }
                        onKeyClick(key, layerKeyInfo)
                    },
                including: isInspectorVisible ? .all : .none
            )
            .contextMenu {
                if isLauncherMode, let onKeyDoubleClick {
                    // Same as double-clicking a launcher key: open its shortcut editor.
                    Button("Edit Shortcut\u{2026}") {
                        onKeyDoubleClick(key, layerKeyInfo)
                    }
                    .accessibilityIdentifier("overlay-key-edit-shortcut-\(key.keyCode)")
                } else {
                    if let onKeyRemap {
                        Button("Remap \u{201C}\(keyMenuName)\u{201D}\u{2026}") {
                            onKeyRemap(key, layerKeyInfo)
                        }
                        .accessibilityIdentifier("overlay-key-remap-\(key.keyCode)")
                    }
                    if let assignmentCommands, key.layoutRole != .touchId {
                        if assignmentCommands.canCopy(key) {
                            Button("Swap Assignment…") { assignmentCommands.beginSwap(key) }
                                .accessibilityIdentifier("overlay-key-swap-\(key.keyCode)")
                            Button("Copy Assignment") { assignmentCommands.copy(key) }
                                .accessibilityIdentifier("overlay-key-copy-\(key.keyCode)")
                        }
                        if assignmentCommands.canPaste(key) {
                            Button("Paste Assignment") { assignmentCommands.paste(key) }
                                .accessibilityIdentifier("overlay-key-paste-\(key.keyCode)")
                        }
                    }
                    if isResettable, let onKeyReset {
                        Button("Reset \u{201C}\(keyMenuName)\u{201D} to Default") {
                            onKeyReset(key)
                        }
                        .accessibilityIdentifier("overlay-key-reset-\(key.keyCode)")
                    }
                }
            }
    }

    private var keyMenuName: String {
        key.label.isEmpty ? String(localized: "Key \(String(key.keyCode))") : key.label.count == 1 ? key.label.uppercased() : key.label
    }

    var keycapBody: some View {
        interactiveKeycap
            .onAppear {
                loadAppIconIfNeeded()
                loadFaviconIfNeeded()
            }
            // Loading also clears an icon that no longer applies, and goes back to
            // the Quick Launcher icon after a layer with its own.
            .onChange(of: layerKeyInfo?.appLaunchIdentifier) { _, _ in loadAppIconIfNeeded() }
            .onChange(of: layerKeyInfo?.urlIdentifier) { _, _ in loadFaviconIfNeeded() }
            .onChange(of: launcherMapping?.id) { _, newValue in
                // Reload icons when launcher mapping changes
                if newValue != nil {
                    loadAppIconIfNeeded()
                    loadFaviconIfNeeded()
                } else {
                    appIcon = nil
                    faviconImage = nil
                }
            }
            // Accessibility: Make each key discoverable and clickable by automation
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier(keycapAccessibilityId)
            .accessibilityLabel(keycapAccessibilityLabel)
            .accessibilityValue(keycapAccessibilityValue)
            .accessibilityHint((actionLegendsForDetails.map(\.hoverLine) + (layerKeyInfo?.windowManagerLegends.map(\.detail) ?? [])).joined(separator: "\n"))
            .windowTooltip(
                .actions(key: key.keyCode == 57 ? String(localized: "Caps Lock") : keyMenuName,
                         layer: currentLayerName, actions: hoverActionLegends),
                id: keycapAccessibilityId
            )
            .accessibilityAddTraits(isAutomationClickable ? .isButton : [])
            .accessibilityAction {
                guard isAutomationClickable, let onKeyClick else { return }
                onKeyClick(key, layerKeyInfo)
            }
    }

    var isAutomationClickable: Bool {
        isInspectorVisible || isLauncherMode || key.layoutRole == .touchId
    }

    /// Accessibility identifier for this keycap
    var keycapAccessibilityId: String {
        "keycap-code-\(key.keyCode)"
    }

    /// Accessibility label describing the key and its current mapping
    var keycapAccessibilityLabel: String {
        if key.layoutRole == .touchId {
            return isInspectorVisible ? String(localized: "Close settings drawer") : String(localized: "Open settings drawer")
        }
        let keyName = key.label.isEmpty ? String(localized: "Key \(String(key.keyCode))") : key.label

        // Launcher mode: describe the app/URL this key launches
        if isLauncherMode, let mapping = launcherMapping {
            return mapping.action.isLaunchApp
                ? String(localized: "\(keyName), launches app \(mapping.action.displayName)")
                : String(localized: "\(keyName), launches website \(mapping.action.displayName)")
        }

        // For dots legend style, describe the visual representation
        if colorway.legendStyle == .dots, colorway.atlas == nil {
            let colorDescription = dotsColorAccessibilityDescription
            if let info = layerKeyInfo, !info.displayLabel.isEmpty, info.displayLabel != keyName {
                return isModifierKey
                    ? String(localized: "\(keyName), \(colorDescription) bar, mapped to \(info.displayLabel)")
                    : String(localized: "\(keyName), \(colorDescription) dot, mapped to \(info.displayLabel)")
            }
            return isModifierKey
                ? String(localized: "\(keyName), \(colorDescription) bar")
                : String(localized: "\(keyName), \(colorDescription) dot")
        }

        guard let info = layerKeyInfo else { return keyName }

        // Layer switch keys
        if info.isLayerSwitch {
            return String(localized: "\(keyName), layer switch to \(info.displayLabel)")
        }

        // App launch keys (non-launcher mode)
        if let appId = info.appLaunchIdentifier {
            return String(localized: "\(keyName), launches \(info.displayLabel.isEmpty ? appId : info.displayLabel)")
        }

        // System action keys
        if let actionId = info.systemActionIdentifier {
            return "\(keyName), \(info.displayLabel.isEmpty ? actionId : info.displayLabel)"
        }

        // URL keys
        if let url = info.urlIdentifier {
            return String(localized: "\(keyName), opens \(info.displayLabel.isEmpty ? url : info.displayLabel)")
        }

        // Tap-hold keys: describe both actions when idle on base layer
        if let idleLabel = tapHoldIdleLabel, !isLauncherMode,
           currentLayerName.lowercased() == "base",
           !info.displayLabel.isEmpty, info.displayLabel != idleLabel
        {
            return String(localized: "\(keyName), tap \(idleLabel), hold \(info.displayLabel)")
        }

        // Standard mapping
        if !info.displayLabel.isEmpty, info.displayLabel != keyName {
            return String(localized: "\(keyName), mapped to \(info.displayLabel)")
        }
        // Left and right Shift share a symbol, so one mapped to the other is named in words.
        if !info.displayLabel.isEmpty, let output = info.outputKey, let code = info.outputKeyCode, code != key.keyCode {
            return String(localized: "\(keyName), mapped to \(KeyAnswerSentence.action(.keystroke(key: output)))")
        }
        return keyName
    }

    /// Accessibility value describing the key's current state
    var keycapAccessibilityValue: String {
        if isPressed, isHoldActive {
            return String(localized: "held", comment: "Keycap accessibility state")
        } else if isPressed {
            return String(localized: "pressed", comment: "Keycap accessibility state")
        } else if isCapsWordActive {
            return String(localized: "Caps Word on", comment: "Keycap accessibility state")
        } else if isOneShot {
            return String(localized: "one-shot active", comment: "Keycap accessibility state")
        } else if isEmphasized {
            return String(localized: "highlighted", comment: "Keycap accessibility state")
        } else if isSelected {
            return String(localized: "selected", comment: "Keycap accessibility state")
        }
        return ""
    }

    /// Human-readable color description for dots legend accessibility
    private var dotsColorAccessibilityDescription: String {
        guard let config = colorway.dotsConfig else { return String(localized: "colored", comment: "Keycap accessibility: dot color") }

        switch config.colorMode {
        case .monochrome:
            return String(localized: "monochrome", comment: "Keycap accessibility state")
        case .rainbow:
            // Map column position to color name
            let totalColumns = Int(layoutTotalWidth)
            guard totalColumns > 1 else { return String(localized: "colored", comment: "Keycap accessibility: dot color") }
            let normalized = CGFloat(key.x) / CGFloat(totalColumns - 1)
            let colorIndex = Int(normalized * CGFloat(DotsLegendConfig.rainbowPalette.count - 1))
            let clampedIndex = max(0, min(colorIndex, DotsLegendConfig.rainbowPalette.count - 1))

            let colorNames = [
                String(localized: "red", comment: "Keycap accessibility: dot color"),
                String(localized: "orange", comment: "Keycap accessibility: dot color"),
                String(localized: "yellow", comment: "Keycap accessibility: dot color"),
                String(localized: "green", comment: "Keycap accessibility: dot color"),
                String(localized: "blue", comment: "Keycap accessibility: dot color"),
                String(localized: "purple", comment: "Keycap accessibility: dot color"),
            ]
            return colorNames[clampedIndex]
        }
    }

    // MARK: - Launcher Mode Exclusions

    var preservesBaseInLauncher: Bool {
        face.preservesBaseInLauncher
    }

    // MARK: - Content Routing by Layout Role

    @ViewBuilder
    var keyContent: some View {
        if colorway.atlas != nil,
           isLayerMode || isLauncherMode || hasLayerMapping || holdLabel != nil || customIcon != nil || zoneSubtitle != nil || tapHoldIdleLabel != nil || face
           .isRemapped(isKeymapTransitioning: isKeymapTransitioning)
        {
            standardKeyContent
        } else if colorway.atlas?.teaKeys?.contains(key.keyCode) == true {
            TeaLegend()
                .foregroundStyle(foregroundColor)
                .frame(width: 18 * scale, height: 18 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let symbol = colorway.atlas?.symbols[String(key.keyCode)] {
            Image(systemName: symbol)
                .font(.system(size: 13 * scale, weight: .medium))
                .foregroundStyle(foregroundColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let control = atlasControl {
            Text(verbatim: control)
                .font(.system(size: (key.layoutRole == .arrow ? 13 : 9) * scale, weight: .semibold))
                .foregroundStyle(foregroundColor)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .padding(.horizontal, 3 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            printedKeyContent
        }
    }

    @ViewBuilder
    private var printedKeyContent: some View {
        // Check legend style first - dots overrides normal content for most keys
        switch colorway.legendStyle {
        case .dots:
            dotsLegendContent
        case .blank:
            // No legend at all
            EmptyView()
        case .iconMods:
            // Icon mods: use symbols for modifiers, standard for others
            iconModsContent
        case .standard:
            standardKeyContent
        }
    }

    /// Standard key content routing (used for .standard legend style)
    @ViewBuilder
    var standardKeyContent: some View {
        // TouchID/Drawer key: ALWAYS show drawer icon regardless of mode
        // Only for keys with .touchId role (keyCode 0xFFFF + label "🔒"),
        // NOT all unmapped keys (layer switches like L0, T1 should show their labels)
        if key.layoutRole == .touchId {
            touchIdContent
        } else if showsActionLegends {
            actionLegendContent
        }
        // Launcher mode: mapped keys show icons, unmapped keys use launcher styling
        // Utility keys (tab, esc, shift, modifiers, arrows, etc.) keep base-layer rendering
        else if isLauncherMode, !preservesBaseInLauncher {
            LauncherModeKeycap(
                baseLabel: baseLabel,
                holdLabel: holdLabel,
                scale: scale,
                fadeAmount: fadeAmount,
                foregroundColor: foregroundColor,
                launcherMapping: launcherMapping,
                appIcon: appIcon,
                faviconImage: faviconImage,
                launcherTransition: launcherTransition,
                iconVisible: iconVisible
            )
        }
        // Layer mode (Vim/Nav): ALL keys use layer styling (action in center, label in top-left)
        else if isLayerMode {
            LayerModeKeycap(
                face: face,
                holdLabel: holdLabel,
                scale: scale,
                foregroundColor: foregroundColor,
                appIcon: appIcon,
                faviconImage: faviconImage
            )
        }
        // Base layer content (multi-legend, novelty, function, app launch, URL, system action, layout roles)
        else {
            BaseKeycap(
                face: face,
                key: key,
                baseLabel: baseLabel,
                scale: scale,
                foregroundColor: foregroundColor,
                colorway: colorway,
                layerKeyInfo: layerKeyInfo,
                holdLabel: holdLabel,
                tapHoldIdleLabel: tapHoldIdleLabel,
                useFloatingLabels: useFloatingLabels,
                shiftLabelOverride: shiftLabelOverride,
                isPressed: isPressed,
                isHoldActive: isHoldActive,
                currentLayerName: currentLayerName,
                isLauncherMode: isLauncherMode,
                isLayerMode: isLayerMode,
                isKeymapTransitioning: isKeymapTransitioning,
                appIcon: appIcon,
                faviconImage: faviconImage,
                systemActionIcon: systemActionIcon,
                zoneSubtitle: zoneSubtitle,
                isLoadingLayerMap: isLoadingLayerMap,
                isCapsLockOn: isCapsLockOn,
                isInlineLayer: isInlineLayer,
                hasLayerMapping: hasLayerMapping
            )
        }
    }
}
