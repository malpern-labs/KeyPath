import KeyPathCore
import KeyPathRulesCore
import SwiftUI

struct SequencesModalView: View {
    typealias Path = LeaderTree.Path
    enum Focus { case outline, search, practice }

    let leaderInstruction: String
    let leaderGesture: String
    let configPath: String
    /// Tests set this, so a picture does not depend on the screen of the Mac that draws it.
    private let screenHeight: CGFloat?
    private let leaveForRule: (String) -> Void
    let onSave: (SequencesConfig) -> Void
    let onCancel: () -> Void

    @State var tree: LeaderTree
    @State var command: LeaderTreeCommand?
    @State var practice: LeaderRehearsal?
    @State var pendingDelete: LeaderTree.Node?
    @State var notice: String?
    @State var dragToken = UUID().uuidString
    @State var dropTarget: Path?
    @State private var showTiming = false
    @State private var confirmCancel = false
    @State private var reading = true
    @State private var sourceIssue: String?
    @FocusState var focus: Focus?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorScheme) var scheme

    init(
        config: SequencesConfig, draft: SequencesConfig? = nil, leaderInstruction: String, leaderGesture: String, collections: [RuleCollection],
        configPath: String, screenHeight: CGFloat? = nil, defaults: UserDefaults = .standard, onOpenRule: @escaping (String) -> Void,
        onSave: @escaping (SequencesConfig) -> Void, onCancel: @escaping () -> Void
    ) {
        _tree = State(initialValue: LeaderTree(config: draft ?? config, saved: config, collections: collections, defaults: defaults))
        self.leaderInstruction = leaderInstruction
        self.leaderGesture = leaderGesture
        self.configPath = configPath
        self.screenHeight = screenHeight
        leaveForRule = onOpenRule
        self.onSave = onSave
        self.onCancel = onCancel
    }

    func onOpenRule(_ target: String) {
        guard !tree.dirty else { return }
        leaveForRule(target)
    }

    private var inputTarget: Focus? {
        guard command == nil else { return nil }
        return practice == nil ? .outline : .practice
    }

    var body: some View {
        // The Settings toolbar and sheet attachment take space above the
        // editor. Some remote desktops have only 340 usable points in all.
        let height = min(574, max(204, (screenHeight ?? NSScreen.main?.visibleFrame.height ?? 710) - 136))
        GeometryReader { geometry in
            editor(compact: geometry.size.height < 420)
        }
        .frame(width: SettingsWindowFit.width)
        .frame(minHeight: 204, idealHeight: height, maxHeight: height)
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(command != nil)
        .accessibilityHidden(command != nil)
        .overlay {
            if let command {
                Color.black.opacity(0.13).ignoresSafeArea()
                LeaderTreeCommandView(tree: tree, command: command) {
                    self.command = nil
                }
                .background(.regularMaterial, in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.2), radius: 22, y: 8)
                .accessibilityAddTraits(.isModal)
                .padding(8)
                .id(command.id)
            }
        }
        .interactiveDismissDisabled(tree.dirty || practice != nil || command != nil)
        .presentationSizing(.fitted)
        // A persistent defaultFocus on the outline reclaims focus after
        // Command-F. Switch focus only when the active editing mode changes.
        .task(id: inputTarget) {
            // The outgoing text field must release first responder before
            // the newly attached practice area or outline can accept keys.
            guard let target = inputTarget else { return }
            await Task.yield()
            if !Task.isCancelled { focus = target }
        }
        .task(id: configPath) { await loadHandwritten() }
    }

    private func editor(compact: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                header(compact: compact)
                if compact {
                    Divider().frame(height: 18)
                    controls(compact: true).fixedSize()
                }
            }
            .frame(height: compact ? 44 : 59)
            Divider()
            HStack(spacing: 0) {
                outline(compact: compact).frame(width: 286).disabled(practice != nil)
                Divider()
                inspector
            }
            if let issue = notice ?? sourceIssue ?? tree.problem {
                Divider()
                HStack {
                    Label(issue, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.primary).lineLimit(2)
                    Spacer()
                    if notice != nil {
                        Button("Dismiss", systemImage: "xmark.circle.fill") { notice = nil }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                            .accessibilityIdentifier("leader-dismiss-notice")
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                .background(.orange.opacity(0.1))
            }
            if !compact {
                Divider()
                controls(compact: false).frame(height: 52)
            }
        }
        .onKeyPress(phases: .down) { press in
            guard practice != nil, command == nil else { return .ignored }
            return rehearse(press)
        }
        .alert("Discard changes?", isPresented: $confirmCancel) {
            Button("Discard Changes", role: .destructive) { onCancel() }
                .accessibilityIdentifier("leader-discard")
            Button("Keep Editing", role: .cancel) {}
                .accessibilityIdentifier("leader-keep-editing")
        }
        .alert("Remove this group?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { node in
            Button("Remove Group", role: .destructive) { tree.remove(node.id) }
                .accessibilityIdentifier("leader-remove-group")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("leader-remove-cancel")
        } message: { node in
            Text("This removes \(node.row.title) and the shortcuts inside it from the tree. Shared rules stay unchanged.")
        }
        .onChange(of: tree.config) { notice = nil }
    }

    private func loadHandwritten() async {
        let path = configPath
        do {
            let paths = try await Task.detached(priority: .userInitiated) {
                do {
                    let text = try String(contentsOfFile: path, encoding: .utf8)
                    return try HandwrittenSequences.read(text).paths
                } catch CocoaError.fileReadNoSuchFile {
                    return []
                }
            }.value
            guard !Task.isCancelled else { return }
            tree.showHandwritten(paths)
            sourceIssue = nil
        } catch {
            sourceIssue = String(localized: "KeyPath can’t safely read your handwritten shortcuts. Check the configuration file before saving.")
        }
        reading = false
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: compact ? 10 : 16) {
            Text("Leader Shortcuts").font(compact ? .headline : .title2.weight(.semibold))
            Spacer()
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a shortcut", text: $tree.search)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .search)
                    .onChange(of: tree.search) {
                        if !tree.query.isEmpty { tree.selection = tree.visible.first?.id ?? [] }
                    }
                    .onKeyPress(.upArrow) { tree.moveCursor(by: -1); return .handled }
                    .onKeyPress(.downArrow) { tree.moveCursor(by: 1); return .handled }
                    .onSubmit { revealSelection() }
                    .accessibilityIdentifier("leader-tree-search")
                if tree.search.isEmpty {
                    Button("⌘F") { focus = .search }
                        .keyboardShortcut("f").buttonStyle(.plain)
                        .foregroundStyle(.secondary).font(.callout)
                        .accessibilityLabel("Find a shortcut")
                        .accessibilityIdentifier("leader-find")
                } else {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { revealSelection() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityIdentifier("leader-clear-search")
                }
            }
            .padding(.horizontal, 10).frame(width: compact ? 156 : 240, height: 29)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(focus == .search ? Color.accentColor : Color.clear, lineWidth: 2))
            Button("Sequence Timing", systemImage: "timer") { showTiming.toggle() }
                .buttonStyle(.plain).labelStyle(.iconOnly).font(.title3)
                .help("Pause between keys").accessibilityIdentifier("leader-timing")
                .popover(isPresented: $showTiming) { timing }
            Menu {
                addMenu(under: [])
            } label: {
                Label("Add under Leader", systemImage: "plus")
            }
            .fixedSize().menuIndicator(.hidden).labelStyle(.iconOnly)
            .help("Add under Leader").accessibilityIdentifier("leader-add-root")
        }
        .padding(.horizontal, compact ? 14 : 20)
        .disabled(practice != nil)
    }

    private var timing: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pause between keys").font(.headline)
            Stepper(value: Binding(get: { tree.config.clampedPauseLimitMs }, set: tree.setPause),
                    in: SequencesConfig.minimumPauseLimitMs ... SequencesConfig.maximumPauseLimitMs,
                    step: SequencesConfig.pauseLimitStepMs)
            {
                Text("\(tree.config.clampedPauseLimitMs) ms").monospacedDigit()
            }
            .accessibilityIdentifier("sequences-modal-timeout-stepper")
            Text("Each key restarts the pause. When it runs out, the shortcut closes.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(width: 245)
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 10 : 14) {
            Button("Undo", systemImage: "arrow.uturn.backward") { tree.undo() }
                .keyboardShortcut(focus == .search ? nil : KeyboardShortcut("z"))
                .disabled(!tree.canUndo || practice != nil)
                .help("Undo").accessibilityIdentifier("leader-undo")
            Button("Redo", systemImage: "arrow.uturn.forward") { tree.redo() }
                .keyboardShortcut(focus == .search ? nil : KeyboardShortcut("z", modifiers: [.command, .shift]))
                .disabled(!tree.canRedo || practice != nil)
                .help("Redo").accessibilityIdentifier("leader-redo")
            Divider().frame(height: 16)
            if !compact {
                Text(verbatim: LeaderTree.breadcrumb(practice?.current ?? tree.selection))
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
            }
            Button {
                togglePractice()
            } label: {
                if practice == nil { Label("Try It", systemImage: "play") }
                else { Label("End Practice", systemImage: "stop.fill") }
            }
            .labelStyle(.titleAndIcon)
            .keyboardShortcut("r").disabled(tree.nodes.isEmpty)
            .accessibilityIdentifier("leader-practice")
            Divider().frame(height: 16)
            Button("Cancel", action: cancel)
                .buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("sequences-modal-cancel-button")
            Button("Save") { onSave(tree.config) }
                .buttonStyle(.borderedProminent).keyboardShortcut("s")
                .disabled(reading || sourceIssue != nil || tree.problem != nil || practice != nil)
                .accessibilityIdentifier("sequences-modal-save-button")
        }
        .labelStyle(.iconOnly).buttonStyle(.plain)
        .padding(.horizontal, compact ? 14 : 20)
    }

    private func cancel() {
        if practice != nil { togglePractice() }
        else if !tree.search.isEmpty || focus == .search { revealSelection() }
        else if tree.dirty { confirmCancel = true }
        else { onCancel() }
    }

    func revealSelection() {
        tree.select(tree.selection)
        focus = .outline
    }

    func edit(_ kind: LeaderTreeCommand.Kind, _ path: Path) {
        notice = nil
        command = LeaderTreeCommand(kind: kind, path: path)
    }
}
