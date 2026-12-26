import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// What KeyPath shows while a layer is active. Each picture is the real view,
/// with its own switch; choosing a picture shows the options for that view.
struct OnScreenSettingsTabView: View {
    enum Display: Hashable { case keyboard, list }

    @Environment(\.services) private var services
    @State private var choice: Display?
    @State private var preview: OnScreenPreview
    private let loadsPreview: Bool

    init(selected: Display? = nil, preview: OnScreenPreview? = nil) {
        _choice = State(initialValue: selected)
        _preview = State(initialValue: preview ?? .sample)
        loadsPreview = preview == nil
    }

    private var selected: Display {
        choice ?? (services.preferences.contextHUDDisplayMode == .hudOnly ? .list : .keyboard)
    }

    var body: some View {
        @Bindable var preferences = services.preferences
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsDesign.cardInset) {
                Text("When you hold a layer key, show").font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 14) {
                    OnScreenDisplayCard(
                        title: String(localized: "Keyboard"), identifier: "settings-on-screen-keyboard",
                        isOn: $preferences.contextHUDDisplayMode.showing(keyboard: true),
                        isSelected: selected == .keyboard, select: { choice = .keyboard }
                    ) {
                        OnScreenKeyboardPicture(keys: preview.keys)
                            .opacity(preferences.overlayOpacity)
                    }
                    OnScreenDisplayCard(
                        title: String(localized: "Shortcut List"), identifier: "settings-on-screen-list",
                        isOn: $preferences.contextHUDDisplayMode.showing(keyboard: false),
                        isSelected: selected == .list, select: { choice = .list }
                    ) {
                        ShortcutHUDView(page: preview.page, previewSize: CGSize(width: 1000, height: 700))
                            .fixedSize()
                            .scaleEffect(0.62)
                    }
                }
                SettingsCard {
                    VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
                        switch selected {
                        case .keyboard: keyboardOptions(preferences)
                        case .list: listOptions(preferences)
                        }
                    }
                }
                SettingsCard { sharedOptions(preferences) }
            }
            .padding(.horizontal, SettingsDesign.pageInset)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .settingsBackground()
        .task {
            if loadsPreview, let current = await OnScreenPreview.current() { preview = current }
        }
    }

    @ViewBuilder
    private func keyboardOptions(_ preferences: PreferencesService) -> some View {
        @Bindable var preferences = preferences
        OnScreenOptionRow(title: String(localized: "Key labels")) {
            Picker("Key labels", selection: $preferences.keyLabelStyle) {
                Text("Auto", comment: "Key label style: match the keyboard").tag(KeyLabelStyle.automatic)
                Text(verbatim: "⌫ ⇥ ⇧").tag(KeyLabelStyle.symbols)
                    .accessibilityLabel(Text("Symbols", comment: "Key label style: show symbols such as ⌫"))
                Text("delete tab", comment: "Key label style example: words printed on the keys").tag(KeyLabelStyle.text)
            }
            .onScreenSegments("settings-key-labels")
        }
        Divider()
        OnScreenOptionRow(title: String(localized: "Keys this layer doesn’t use")) {
            Picker("Keys this layer doesn’t use", selection: $preferences.unmappedLayerKeyStyle) {
                Text("Normal", comment: "Overlay idle appearance: full opacity").tag(UnmappedLayerKeyStyle.baseLayer)
                Text("Dimmed", comment: "Overlay idle appearance: dimmed").tag(UnmappedLayerKeyStyle.dimmed)
            }
            .onScreenSegments("settings-unmapped-layer-keys")
        }
        Divider()
        OnScreenOptionRow(title: String(localized: "Keys with several actions")) {
            Picker("Keys with several actions", selection: $preferences.overlayHidesActionLegends) {
                Text("All labels", comment: "Overlay keys with several actions: show every label").tag(false)
                Text("Fewer", comment: "Overlay keys with several actions: show fewer labels").tag(true)
            }
            .onScreenSegments("settings-overlay-action-legends")
        }
        Divider()
        OverlayOpacityRow()
        Divider()
        SettingsToggleRow(
            title: String(localized: "Fade when idle"),
            subtitle: String(localized: "The overlay fades after a while without typing."),
            isOn: $preferences.overlayFadesWhenIdle,
            identifier: "settings-overlay-fade-when-idle"
        )
        Divider()
        OnScreenOptionRow(title: String(localized: "Layout, keycaps and colors")) {
            Button("Customize…") {
                LiveKeyboardOverlayController.shared.showInspector(section: .layout)
            }
            .settingsAction()
            .accessibilityIdentifier("settings-overlay-customize")
        }
    }

    @ViewBuilder
    private func listOptions(_ preferences: PreferencesService) -> some View {
        @Bindable var preferences = preferences
        SettingsToggleRow(
            title: String(localized: "Show next keys when I pause"),
            subtitle: String(localized: "During a sequence, type ahead or browse the choices with the arrow keys. Works even when the list is off for layers."),
            isOn: $preferences.showSequenceHints,
            identifier: "settings-sequence-hints"
        )
    }

    private func sharedOptions(_ preferences: PreferencesService) -> some View {
        @Bindable var preferences = preferences
        return VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
            SettingsControlRow(
                title: String(localized: "Appears after"),
                icon: "timer",
                help: String(localized: "Only changes when hints appear. Your shortcuts respond immediately.")
            ) {
                Picker("Appears after", selection: $preferences.hintDelay) {
                    ForEach(HintDelay.allCases, id: \.self) { delay in
                        Text(delay.displayName).tag(delay)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
                .accessibilityIdentifier("settings-hint-delay")
                .disabled(!preferences.showSequenceHints && preferences.contextHUDDisplayMode == .none)
            }
            Divider()
            SettingsToggleRow(
                title: String(localized: "Always explain password fields"),
                subtitle: String(localized: "macOS uses your original keys there. KeyPath normally says so only the first three times."),
                isOn: $preferences.alwaysShowSecureInputBadge,
                identifier: "settings-secure-input-badge"
            )
            Divider()
            SettingsDetailRow(
                title: String(localized: "Hidden apps, shortcuts and alerts"), icon: "eye.slash",
                action: String(localized: "More…"), identifier: "settings-on-screen-more"
            ) {
                VStack(alignment: .leading, spacing: SettingsDesign.cardInset) {
                    SettingsToggleRow(
                        title: String(localized: "Global shortcuts"),
                        subtitle: String(localized: "⌥⌘K toggles the overlay, ⌥⌘L resets and centers it, and ⌥⌘D toggles the inspector."),
                        isOn: Binding(
                            get: { GlobalHotkeyService.shared.isEnabled },
                            set: { GlobalHotkeyService.shared.isEnabled = $0 }
                        ),
                        identifier: "settings-global-hotkey-toggle"
                    )
                    LayerIndicatorToggle()
                    Divider()
                    Text("Hide Overlay in Specific Apps").font(.body.weight(.medium))
                    OverlayExclusionsView()
                }
            }
        }
    }
}

extension ContextHUDDisplayMode {
    init(keyboard: Bool, list: Bool) {
        self = switch (keyboard, list) {
        case (true, true): .both
        case (true, false): .overlayOnly
        case (false, true): .hudOnly
        case (false, false): .none
        }
    }
}

private extension Binding where Value == ContextHUDDisplayMode {
    /// One switch per picture over the single saved mode.
    func showing(keyboard: Bool) -> Binding<Bool> {
        Binding<Bool>(
            get: { keyboard ? wrappedValue.showsKeyboard : wrappedValue.showsShortcutList },
            set: { on in
                wrappedValue = keyboard
                    ? .init(keyboard: on, list: wrappedValue.showsShortcutList)
                    : .init(keyboard: wrappedValue.showsKeyboard, list: on)
            }
        )
    }
}

private extension View {
    func onScreenSegments(_ identifier: String) -> some View {
        pickerStyle(.segmented).labelsHidden().frame(width: 190, alignment: .trailing).accessibilityIdentifier(identifier)
    }
}

private struct OnScreenOptionRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: SettingsDesign.rowGap) {
            Text(title).font(.body.weight(.medium))
            Spacer(minLength: SettingsDesign.rowGap)
            control
        }
    }
}

private struct OnScreenDisplayCard<Picture: View>: View {
    let title: String
    let identifier: String
    @Binding var isOn: Bool
    let isSelected: Bool
    let select: () -> Void
    @ViewBuilder let picture: Picture
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            Button(action: select) {
                backdrop
                    .frame(height: 160)
                    .overlay { picture.allowsHitTesting(false).accessibilityHidden(true) }
                    .saturation(isOn ? 1 : 0.3)
                    .opacity(isOn ? 1 : 0.6)
                    .clipped()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(title) options"))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier(identifier)
            HStack {
                Text(title).font(.body.weight(.semibold))
                Spacer()
                Toggle(title, isOn: Binding(get: { isOn }, set: { isOn = $0
                    select()
                }))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityIdentifier(identifier + "-toggle")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
        }
        .background(SettingsDesign.groupFill)
        .clipShape(RoundedRectangle(cornerRadius: SettingsDesign.cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: SettingsDesign.cornerRadius)
            .strokeBorder(isSelected ? Color.accentColor : SettingsDesign.groupStroke, lineWidth: isSelected ? 2.5 : 1))
    }

    /// A stand-in desktop, so the overlay's transparency is visible.
    private var backdrop: some View {
        LinearGradient(
            colors: scheme == .dark
                ? [Color(red: 0.13, green: 0.18, blue: 0.32), Color(red: 0.30, green: 0.18, blue: 0.36)]
                : [Color(red: 0.72, green: 0.84, blue: 0.98), Color(red: 0.93, green: 0.82, blue: 0.93)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }
}

/// The real overlay keyboard, in the layout and keymap the person chose.
private struct OnScreenKeyboardPicture: View {
    let keys: [UInt16: LayerKeyInfo]
    @Environment(\.colorScheme) private var scheme
    @AppStorage(LayoutPreferences.layoutIdKey) private var layoutID = LayoutPreferences.defaultLayoutId
    @AppStorage(KeymapPreferences.keymapIdKey) private var keymapID = LogicalKeymap.defaultId
    @AppStorage(KeymapPreferences.includePunctuationStoreKey) private var punctuationStore = "{}"

    var body: some View {
        let layout = PhysicalLayout.find(id: layoutID) ?? .macBookUS
        let width: CGFloat = 640
        let height = width * layout.totalHeight / layout.totalWidth
        OverlayKeyboardView(
            layout: layout,
            keymap: .resolve(id: keymapID),
            includeKeymapPunctuation: KeymapPreferences.includePunctuation(for: keymapID, store: punctuationStore),
            pressedKeyCodes: [],
            isDarkMode: scheme == .dark,
            currentLayerName: "nav",
            layerKeyMap: keys
        )
        .frame(width: width, height: height)
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .fixedSize()
        .scaleEffect(min(292 / (width + 28), 144 / (height + 28)))
    }
}

/// The Navigation layer as the person has it, or a sample until it is known.
struct OnScreenPreview {
    var keys: [UInt16: LayerKeyInfo]
    var page: ShortcutPage

    /// The list picture has room for one short column.
    static let listRows = 6

    @MainActor
    static func current() async -> OnScreenPreview? {
        guard !TestEnvironment.isRunningTests,
              let keys = LiveKeyboardOverlayController.shared.viewModel.prebuiltLayerMappings["nav"]
        else { return nil }
        let enabled = await RuleCollectionStore.shared.loadCollections().filter(\.isEnabled)
        return make(keys: keys, collections: enabled)
    }

    /// Nil when the layer has nothing to show, so the sample stays.
    @MainActor
    static func make(keys: [UInt16: LayerKeyInfo], collections: [RuleCollection]) -> OnScreenPreview? {
        let model = ContextHUDViewModel()
        model.update(layerName: "nav", keyMap: keys, collections: collections, style: .shortcuts)
        var page = ShortcutPage(layer: "nav", groups: model.groups)
        guard !page.rows.isEmpty else { return nil }
        page.rows = page.rows.prefix(listRows).map { row in
            var row = row
            row.section = nil
            row.detail = nil
            return row
        }
        return OnScreenPreview(keys: keys, page: page)
    }

    static let sample: OnScreenPreview = {
        func key(_ label: String, _ output: String, _ code: UInt16) -> LayerKeyInfo {
            .mapped(displayLabel: label, outputKey: output, outputKeyCode: code, collectionId: RuleCollectionIdentifier.vimNavigation)
        }
        var page = ShortcutPage()
        page.rows = [
            ("H", String(localized: "Left"), "arrow.left"), ("J", String(localized: "Down"), "arrow.down"),
            ("K", String(localized: "Up"), "arrow.up"), ("L", String(localized: "Right"), "arrow.right"),
        ].map { .init(key: $0.0, title: $0.1, symbol: $0.2, color: .blue) }
        return OnScreenPreview(
            keys: [4: key("←", "left", 123), 38: key("↓", "down", 125), 40: key("↑", "up", 126), 37: key("→", "right", 124)],
            page: page
        )
    }()
}
