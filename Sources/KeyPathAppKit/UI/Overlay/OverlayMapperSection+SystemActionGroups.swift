import AppKit
import KeyPathRulesCore
import SwiftUI

extension OverlayMapperSection {
    // MARK: - Output-Type Picker (drill-down)

    /// Fixed popover size. A stable frame is the whole point of the drill-down:
    /// the picker swaps pages instead of growing in place, so the hoisted
    /// window-anchored layer never has to re-measure or reposition mid-interaction
    /// (which is what left the old inline-expand rows unresponsive).
    private var outputPickerWidth: CGFloat {
        280
    }

    private var outputPickerHeight: CGFloat {
        340
    }

    /// Output-type picker. An iPhone-style drill-down: the root page lists the
    /// output types; the three with sub-choices (System Action, Launch App, Go
    /// to Layer) slide over to their own page rather than expanding in place.
    var systemActionPopover: some View {
        ZStack(alignment: .top) {
            switch viewModel.outputPickerPage {
            case .root:
                OutputActionSearch(
                    apps: knownApps,
                    onSelect: chooseOutputAction,
                    onDismiss: { isSystemActionPickerOpen = false }
                ) {
                    outputPickerRootPage
                }
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .transition(.move(edge: .leading))
            case .systemActions:
                outputPickerSubPage(title: String(localized: "System Action")) {
                    SystemActionGridView(
                        groups: OutputActionGrouping.detailed,
                        selectedActionID: pickerSelection.system?.id,
                        style: .iconTile,
                        onSelect: { action in
                            chooseOutputAction(.systemAction(id: action.id))
                        }
                    )
                }
                .transition(.move(edge: .trailing))
            case .launchApps:
                outputPickerSubPage(title: String(localized: "Launch App")) {
                    launchAppsExpandedContent
                }
                .transition(.move(edge: .trailing))
            case .layers:
                outputPickerSubPage(title: String(localized: "Go to Layer")) {
                    layersExpandedContent
                }
                .transition(.move(edge: .trailing))
            }
        }
        .frame(width: outputPickerWidth, alignment: .top)
        .windowAnchoredPopoverHeight(outputPickerHeight)
        .pickerPopoverChrome()
        .onAppear {
            // Always open at the root list; the selected type is shown with a
            // checkmark there, and a predictable entry point avoids surprising
            // the user with a deep page on reopen.
            viewModel.outputPickerPage = outputPickerStartPage
            outputPickerStartPage = .root
            viewModel.launchAppSearchText = ""
            loadKnownApps()
        }
        .sheet(isPresented: $showingNewLayerDialog) {
            newLayerDialogContent
        }
    }

    /// The action saved on the added row the picker was opened for; empty for Tap.
    var pickerAddedAction: String {
        viewModel.outputPickerTarget.addedBehavior.map { viewModel.addedAction(for: $0) } ?? ""
    }

    /// What the row being edited does now, for the picker's checkmarks.
    private struct PickerSelection {
        var key: String?
        var system: SystemActionInfo?
        var app: AppLaunchInfo?
        var url: String?
        var folder: String?
        var script: String?
        var layer: String?

        var isKeystroke: Bool {
            system == nil && app == nil && url == nil && folder == nil && script == nil && layer == nil
        }
    }

    private var pickerSelection: PickerSelection {
        func name(_ path: String) -> String {
            URL(fileURLWithPath: path).lastPathComponent
        }
        var selection = PickerSelection()
        guard viewModel.outputPickerTarget != .tap else {
            selection.key = viewModel.outputSequence?.keys.first?.baseKey
            selection.system = viewModel.selectedSystemAction
            selection.app = viewModel.selectedApp
            selection.url = viewModel.selectedURL
            selection.folder = viewModel.selectedFolder.map { $0.name ?? name($0.path) }
            selection.script = viewModel.selectedScript.map { $0.name ?? name($0.path) }
            selection.layer = viewModel.selectedLayerOutput
            return selection
        }
        if viewModel.outputPickerTarget == .hold, let layer = currentHoldLegend?.targetLayer {
            selection.layer = layer
            return selection
        }
        let action = pickerAddedAction
        guard !action.isEmpty else { return selection }
        if let system = SystemActionInfo.find(byOutput: action) {
            selection.system = system
            return selection
        }
        switch KanataBehaviorRenderer.parseActionString(action) {
        case let .keystroke(key): selection.key = key
        case let .launchApp(app, bundleId): selection.app = viewModel.appLaunchInfo(for: bundleId ?? app)
        case let .openURL(url): selection.url = url
        case let .openFolder(path, _): selection.folder = name(path)
        case let .runScript(path, _): selection.script = name(path)
        case let .activateLayer(layer): selection.layer = layer
        default: break
        }
        return selection
    }

    /// Keystroke: an added row records its key; Tap goes back to the key itself.
    private func chooseKeystroke() {
        isSystemActionPickerOpen = false
        let kind = viewModel.outputPickerTarget
        if kind != .tap {
            selectBehavior(kind)
            toggleRecordingForCurrentSlot()
            return
        }
        viewModel.selectedLayerOutput = nil
        if viewModel.advancedBehavior.hasAdvancedConfig, let key = viewModel.inputSequence?.keys.first?.baseKey {
            // Reverting deletes the whole rule, and Hold or multi-tap with it.
            viewModel.selectOutputKeystroke(key)
        } else {
            viewModel.revertToKeystroke()
        }
    }

    private func chooseOutputAction(_ action: KeyAction) {
        switch action {
        case let .keystroke(key):
            if applyToAddedRow(key) { return }
            viewModel.selectOutputKeystroke(key)
        case let .systemAction(id):
            guard let action = SystemActionInfo.allActions.first(where: { $0.id == id }),
                  action.isSupportedInDriverlessSession
            else { return }
            if applyToAddedRow(action.kanataOutput) { return }
            viewModel.stopRecording(replacingOutput: true)
            viewModel.selectedLayerOutput = nil
            viewModel.selectSystemAction(action)
        case let .launchApp(name, bundleId):
            guard let app = knownApps.first(where: { $0.name == name && $0.bundleIdentifier == bundleId }) else { return }
            selectKnownOutputApp(app)
        default:
            return
        }
        isSystemActionPickerOpen = false
    }

    // MARK: - Root Page

    private var outputPickerRootPage: some View {
        let selection = pickerSelection

        return ScrollView {
            VStack(spacing: 0) {
                KeystrokePresetGridView(selectedKey: selection.key) { key in
                    chooseOutputAction(.keystroke(key: key))
                }
                .padding(6)

                PopoverListDivider()

                outputTypeLeafRow(
                    title: String(localized: "Keystroke"),
                    icon: "keyboard",
                    isSelected: selection.isKeystroke,
                    accessibilityID: "overlay-mapper-output-keystroke"
                ) {
                    chooseKeystroke()
                }

                PopoverListDivider()

                outputTypeNavRow(
                    title: String(localized: "System Action"),
                    icon: "gearshape",
                    isSelected: selection.system != nil,
                    detail: selection.system?.name,
                    accessibilityID: "overlay-mapper-output-system-action"
                ) {
                    viewModel.outputPickerPage = .systemActions
                }

                PopoverListDivider()

                outputTypeNavRow(
                    title: String(localized: "Launch App"),
                    icon: "app.fill",
                    customIcon: selection.app?.icon,
                    isSelected: selection.app != nil,
                    detail: selection.app?.name,
                    accessibilityID: "overlay-mapper-output-launch-app"
                ) {
                    viewModel.outputPickerPage = .launchApps
                }

                PopoverListDivider()

                outputTypeLeafRow(
                    title: String(localized: "Open URL"),
                    icon: "link",
                    isSelected: selection.url != nil,
                    detail: selection.url.map { KeyMappingFormatter.extractDomain(from: $0) },
                    accessibilityID: "overlay-mapper-output-url"
                ) {
                    isSystemActionPickerOpen = false
                    viewModel.showURLInputDialog()
                }

                PopoverListDivider()

                outputTypeLeafRow(
                    title: String(localized: "Open Folder"),
                    icon: "folder.fill",
                    isSelected: selection.folder != nil,
                    detail: selection.folder,
                    accessibilityID: "overlay-mapper-output-folder"
                ) {
                    isSystemActionPickerOpen = false
                    browseForFolder()
                }

                PopoverListDivider()

                outputTypeLeafRow(
                    title: String(localized: "Run Script"),
                    icon: "terminal.fill",
                    isSelected: selection.script != nil,
                    detail: selection.script,
                    accessibilityID: "overlay-mapper-output-script"
                ) {
                    isSystemActionPickerOpen = false
                    browseForScript()
                }

                PopoverListDivider()

                outputTypeNavRow(
                    title: String(localized: "Go to Layer"),
                    icon: "square.stack.3d.up",
                    isSelected: selection.layer != nil,
                    detail: selection.layer?.capitalized,
                    accessibilityID: "overlay-mapper-output-go-to-layer"
                ) {
                    Task { await viewModel.refreshAvailableLayers() }
                    viewModel.outputPickerPage = .layers
                }
            }
            .padding(.vertical, 6)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Sub-Page Scaffold

    /// A sub-page: a back header that returns to the root list, then the
    /// category's content. The content reuses the same leaf-row lists the
    /// inline version used (`launchAppsExpandedContent`, `layersExpandedContent`,
    /// `SystemActionGridView`); each row selects and closes the popover.
    private func outputPickerSubPage(
        title: String,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    viewModel.outputPickerPage = .root
                }
            } label: {
                HStack(spacing: 6) {
                    if viewModel.change == nil {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                    }
                    Text(title)
                        .font(.body.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(LayerPickerItemButtonStyle())
            .focusable(false)
            // Open an App asks only which app; the other kinds are in More choices.
            .disabled(viewModel.change != nil)
            .accessibilityIdentifier("overlay-mapper-output-back")

            PopoverListDivider()

            ScrollView {
                content()
                    .padding(.vertical, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: - Row Builders

    /// A terminal output type: selecting it applies the output and closes the
    /// popover (Keystroke, Open URL, Open Folder, Run Script).
    private func outputTypeLeafRow(
        title: String,
        icon: String,
        isSelected: Bool,
        detail: String? = nil,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 24)
                Image(systemName: icon)
                    .font(.body)
                    .frame(width: 20)
                Text(title)
                    .font(.body)
                Spacer()
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(LayerPickerItemButtonStyle())
        .focusable(false)
        .accessibilityIdentifier(accessibilityID)
    }

    /// An output type with sub-choices: tapping it drills into a sub-page.
    /// The trailing chevron points right to signal navigation.
    private func outputTypeNavRow(
        title: String,
        icon: String,
        customIcon: NSImage? = nil,
        isSelected: Bool,
        detail: String? = nil,
        accessibilityID: String,
        navigate: @escaping () -> Void
    ) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) {
                navigate()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 24)
                if let customIcon {
                    Image(nsImage: customIcon)
                        .resizable()
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: icon)
                        .font(.body)
                        .frame(width: 20)
                }
                Text(title)
                    .font(.body)
                Spacer()
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(LayerPickerItemButtonStyle())
        .focusable(false)
        .accessibilityIdentifier(accessibilityID)
    }

    // MARK: - Folder / Script Pickers

    /// Browse for a folder using NSOpenPanel
    private func browseForFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Select a folder to open")
        panel.prompt = String(localized: "Select")

        guard panel.runModal() == .OK, let url = panel.url else { return }

        let path: String = if url.path.hasPrefix(NSHomeDirectory()) {
            url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        } else {
            url.path
        }

        if applyToAddedRow(KeyAction.openFolder(path: path, name: nil).kanataOutput) { return }
        viewModel.selectFolder(path: path, name: url.lastPathComponent)
    }

    /// Browse for a script file using NSOpenPanel
    private func browseForScript() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Select a script file")
        panel.prompt = String(localized: "Select")
        panel.allowedContentTypes = [.shellScript, .unixExecutable]

        guard panel.runModal() == .OK, let url = panel.url else { return }

        let path: String = if url.path.hasPrefix(NSHomeDirectory()) {
            url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        } else {
            url.path
        }

        let name = url.deletingPathExtension().lastPathComponent
        let script = MapperViewModel.PickedScript(path: path, name: name)
        if viewModel.holdUntilScriptsAllowed(script) { return }
        applyScript(script)
    }

    /// Save a picked script on the row the picker was opened for.
    func applyScript(_ script: MapperViewModel.PickedScript) {
        if applyToAddedRow(KeyAction.runScript(path: script.path, name: nil).kanataOutput) { return }
        viewModel.selectScript(path: script.path, name: script.name)
    }
}
