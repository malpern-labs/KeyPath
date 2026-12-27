import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// Prototype: the overlay's keyboard drawn two ways from the same answer, the
/// SwiftUI keycaps above and the Metal keyboard below, both following real
/// typing and layers, so the two can be compared by feel.
struct OverlayComparisonView: View {
    enum Showing: String, CaseIterable, Identifiable {
        case both = "Both"
        case swiftUI = "SwiftUI"
        case metal = "Metal"

        var id: String {
            rawValue
        }
    }

    let viewModel: KeyboardVisualizationViewModel

    @AppStorage("overlayComparisonShowing") private var showing: Showing = .both
    @AppStorage(LayoutPreferences.layoutIdKey) private var selectedLayoutId = LayoutPreferences.defaultLayoutId
    @AppStorage(KeymapPreferences.keymapIdKey) private var selectedKeymapId = LogicalKeymap.defaultId
    @AppStorage(KeymapPreferences.includePunctuationStoreKey) private var punctuationStore = "{}"
    @State private var installedPackIDs: Set<String> = []
    @Environment(\.services) private var services

    private var layout: PhysicalLayout {
        PhysicalLayout.find(id: selectedLayoutId) ?? .macBookUS
    }

    private var keymap: LogicalKeymap {
        .resolve(id: selectedKeymapId)
    }

    private var includePunctuation: Bool {
        KeymapPreferences.includePunctuation(for: selectedKeymapId, store: punctuationStore)
    }

    var body: some View {
        let aspect = layout.totalWidth / layout.totalHeight
        VStack(spacing: 10) {
            HStack {
                Picker("Show", selection: $showing) {
                    ForEach(Showing.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("overlay-comparison-showing")
                .labelsHidden()
                .frame(width: 240)
                Spacer()
                OverlayComparisonLayerName(viewModel: viewModel)
            }
            OverlayComparisonLookPickers(preferences: services.preferences)
            if showing != .metal {
                pane("SwiftUI") {
                    OverlayComparisonSwiftUIKeyboard(
                        viewModel: viewModel, layout: layout, keymap: keymap,
                        includePunctuation: includePunctuation, installedPackIDs: installedPackIDs
                    )
                }
                .aspectRatio(aspect, contentMode: .fit)
            }
            if showing != .swiftUI {
                pane("Metal") {
                    OverlayComparisonMetalKeyboard(
                        viewModel: viewModel, layout: layout, keymap: keymap,
                        includePunctuation: includePunctuation, installedPackIDs: installedPackIDs
                    )
                }
                .aspectRatio(aspect, contentMode: .fit)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task {
            let records = await InstalledPackTracker.shared.allInstalled()
            installedPackIDs = Set(records.map(\.packID))
        }
    }

    private func pane(_ name: String, @ViewBuilder content: () -> some View) -> some View {
        content()
            .overlay(alignment: .topLeading) {
                Text(name)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.thinMaterial, in: Capsule())
                    .padding(4)
                    .allowsHitTesting(false)
            }
    }
}

/// Prototype looks for a held layer. They change the real overlay too.
enum OverlayComparisonBacklight {
    static let key = "KeyPath.OverlayComparison.MacBookBacklight"
}

private struct OverlayComparisonLookPickers: View {
    @Bindable var preferences: PreferencesService
    @AppStorage(OverlayComparisonBacklight.key) private var isBacklit = false

    var body: some View {
        HStack(spacing: 16) {
            Picker("Key labels", selection: $preferences.layerKeyLabelStyle) {
                ForEach(LayerKeyLabelStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .accessibilityIdentifier("overlay-comparison-key-labels")
            .frame(width: 220)
            Picker("Unused keys", selection: $preferences.unmappedLayerKeyStyle) {
                ForEach(UnmappedLayerKeyStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .accessibilityIdentifier("overlay-comparison-unused-keys")
            .frame(width: 220)
            Toggle("MacBook backlight", isOn: $isBacklit)
                .accessibilityIdentifier("overlay-comparison-backlight")
                .help("Metal keyboard only, in dark mode")
            Spacer()
        }
    }
}

private struct OverlayComparisonLayerName: View {
    let viewModel: KeyboardVisualizationViewModel

    var body: some View {
        Text(viewModel.currentLayerName)
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
    }
}

/// Today's overlay keyboard, as the overlay window builds it, without editing.
private struct OverlayComparisonSwiftUIKeyboard: View {
    let viewModel: KeyboardVisualizationViewModel
    let layout: PhysicalLayout
    let keymap: LogicalKeymap
    let includePunctuation: Bool
    let installedPackIDs: Set<String>

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        OverlayKeyboardView(
            layout: layout,
            keymap: keymap,
            includeKeymapPunctuation: includePunctuation,
            isDarkMode: colorScheme == .dark,
            currentLayerName: viewModel.currentLayerName,
            isLoadingLayerMap: viewModel.isLoadingLayerMap,
            layerKeyMap: viewModel.layerKeyMap,
            liveKeys: viewModel.liveKeys,
            emphasizedKeyCodes: viewModel.emphasizedKeyCodes,
            oneShotKeyCodes: viewModel.oneShotHighlightedKeyCodes,
            capsWordKeyCodes: viewModel.capsWordKeyCodes,
            tapHoldIdleLabels: viewModel.tapHoldIdleLabels,
            customIcons: viewModel.customIcons,
            isLauncherMode: viewModel.isLauncherModeActive,
            launcherMappings: viewModel.launcherMappings,
            activeZoneColors: PackZoneResolver.activeZoneColors(
                installedPackIDs: installedPackIDs, layerName: viewModel.currentLayerName
            ),
            activeZoneSubtitles: PackZoneResolver.activeZoneSubtitles(
                installedPackIDs: installedPackIDs, layerName: viewModel.currentLayerName
            )
        )
        .environment(viewModel)
    }
}

/// The same keyboard on the Metal renderer. The scene is rebuilt only when
/// what the keys show changes; a press changes the interaction alone.
private struct OverlayComparisonMetalKeyboard: View {
    let viewModel: KeyboardVisualizationViewModel
    let layout: PhysicalLayout
    let keymap: LogicalKeymap
    let includePunctuation: Bool
    let installedPackIDs: Set<String>

    @Environment(\.services) private var services
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("overlayColorwayId") private var colorwayId = GMKColorway.default.id
    @AppStorage(OverlayComparisonBacklight.key) private var isBacklit = false
    @State private var entrance = KeyboardStageEntranceController(settled: true)

    var body: some View {
        let stage = OverlayStageScene.make(
            faces: faces,
            colorway: GMKColorway.find(id: colorwayId) ?? .default,
            displayMode: displayMode,
            appIcon: { [iconResolver = services.iconResolver] in iconResolver.resolveAppIcon(for: $0) }
        )
        ZStack {
            OverlayComparisonMetalHost(viewModel: viewModel, scene: stage.scene, entrance: entrance)
            OverlayStageGlyphs(stage: stage)
                .equatable()
                .allowsHitTesting(false)
        }
    }

    private var displayMode: KeyboardStageDisplayMode {
        var mode = KeyboardStageDisplayMode(
            appearance: colorScheme == .dark ? .dark : .light,
            reduceMotion: false, reduceTransparency: false, increaseContrast: false
        )
        mode.backlit = isBacklit
        return mode
    }

    private var faces: OverlayKeyFaceSource {
        let layer = viewModel.currentLayerName
        return OverlayKeyFaceSource(
            layout: layout,
            keymap: keymap,
            includeKeymapPunctuation: includePunctuation,
            layerKeyMap: viewModel.layerKeyMap,
            launcherMappings: viewModel.launcherMappings,
            zoneColors: PackZoneResolver.activeZoneColors(installedPackIDs: installedPackIDs, layerName: layer),
            zoneSubtitles: PackZoneResolver.activeZoneSubtitles(installedPackIDs: installedPackIDs, layerName: layer),
            emphasizedKeyCodes: viewModel.emphasizedKeyCodes,
            oneShotKeyCodes: viewModel.oneShotHighlightedKeyCodes,
            capsWordKeyCodes: viewModel.capsWordKeyCodes,
            tapHoldIdleLabels: viewModel.tapHoldIdleLabels,
            customIcons: viewModel.customIcons,
            context: OverlayKeyFace.Context(
                layerName: layer,
                isLauncherMode: viewModel.isLauncherModeActive,
                unmappedStyle: services.preferences.unmappedLayerKeyStyle,
                labelStyle: services.preferences.layerKeyLabelStyle
            ),
            systemActionSymbol: { [iconResolver = services.iconResolver] in iconResolver.systemActionSymbol(for: $0) }
        )
    }
}

/// The only view that follows every press, so a press never rebuilds the scene.
private struct OverlayComparisonMetalHost: View {
    let viewModel: KeyboardVisualizationViewModel
    let scene: KeyboardStageScene
    let entrance: KeyboardStageEntranceController

    @State private var interaction = KeyboardStageInteractionState.idle
    /// Says when the keyboard below is the SwiftUI stand-in, so nobody judges it as Metal.
    @State private var backendReport = KeyboardStageBackendReport()

    var body: some View {
        KeyboardStageHost(scene: scene, interaction: interaction, renderer: .metal, entrance: entrance)
            .environment(\.keyboardStageDrawsWhenNotKey, true)
            .environment(\.keyboardStageBackendReport, backendReport)
            .environment(\.keyboardStageIsInteractive, false)
            .overlay(alignment: .bottom) {
                if let reason = backendReport.fallbackReason {
                    Text("Not Metal: \(reason)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.red.opacity(0.85), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(6)
                        .accessibilityIdentifier("overlay-comparison-fallback-note")
                }
            }
            .onChange(of: viewModel.keyVisualStates, initial: true) { _, states in
                let pressed = Set(states.filter(\.value.isPressed).keys)
                let held = Set(states.filter(\.value.isHoldActive).keys)
                guard pressed != interaction.pressedKeyCodes || held != interaction.heldKeyCodes else { return }
                interaction = KeyboardStageInteractionState(
                    pressedKeyCodes: pressed,
                    heldKeyCodes: held,
                    phase: pressed.count >= interaction.pressedKeyCodes.count ? .press : .release,
                    revision: interaction.revision &+ 1
                )
            }
    }
}

/// Symbols and app icons, drawn by SwiftUI over the Metal keys.
private struct OverlayStageGlyphs: View, Equatable {
    let stage: OverlayStageScene

    var body: some View {
        GeometryReader { proxy in
            let projection = KeyboardStageProjection(scene: stage.scene, size: proxy.size)
            let keys = Dictionary(uniqueKeysWithValues: stage.scene.keys.map { ($0.id, $0) })
            ForEach(stage.glyphs) { glyph in
                if let key = keys[glyph.id] {
                    let frame = projection.projectKey(key)
                    let side = min(frame.width, frame.height) * 0.46
                    Group {
                        switch glyph.kind {
                        case let .symbol(name):
                            Image(systemName: name)
                                .font(.system(size: side * 0.8, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                        case let .icon(image):
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: side, height: side)
                        }
                    }
                    .position(x: frame.midX, y: frame.midY)
                }
            }
        }
    }
}

/// A floating window that stays visible while the person types in another app.
@MainActor
final class OverlayComparisonWindowController: NSWindowController, NSWindowDelegate {
    private static var current: OverlayComparisonWindowController?

    /// The overlay's own state: layer changes are delivered to it alone.
    private let viewModel = LiveKeyboardOverlayController.shared.viewModel
    private var wasCapturing = false

    static func show() {
        if current == nil { current = OverlayComparisonWindowController() }
        current?.showWindow(nil)
        current?.window?.orderFrontRegardless()
    }

    private init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Overlay comparison (prototype)"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.center()
        super.init(window: panel)
        let hosting = NSHostingController(rootView: OverlayComparisonView(viewModel: viewModel))
        // The keyboards fit whatever size the window has, so the window keeps its own.
        hosting.sizingOptions = []
        panel.contentViewController = hosting
        panel.setContentSize(NSSize(width: 760, height: 730))
        panel.contentMinSize = NSSize(width: 520, height: 300)
        panel.center()
        panel.delegate = self
        wasCapturing = viewModel.isCapturing
        viewModel.captureHolds += 1
        viewModel.startCapturing()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_: Notification) {
        viewModel.captureHolds -= 1
        // Leave capture as the overlay had it.
        if !wasCapturing, !LiveKeyboardOverlayController.shared.isVisible { viewModel.stopCapturing() }
        Self.current = nil
    }
}
