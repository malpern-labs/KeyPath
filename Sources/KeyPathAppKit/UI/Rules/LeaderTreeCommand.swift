import KeyPathRulesCore
import SwiftUI
import UniformTypeIdentifiers

struct LeaderTreeCommand: Identifiable {
    enum Kind: Equatable {
        case changeKey, rename, changeAction, newGroup, newShortcut, link(RuleCollectionLayer)
    }

    let id = UUID()
    let kind: Kind
    /// Existing node for changes, parent for insertions.
    let path: LeaderTree.Path

    var title: String {
        switch kind {
        case .changeKey: String(localized: "Change Key")
        case .rename: String(localized: "Rename")
        case .changeAction: String(localized: "Change Action")
        case .newGroup: String(localized: "New Group")
        case .newShortcut: String(localized: "Add Shortcut")
        case let .link(layer): String(localized: "Link \(layer.displayName)")
        }
    }
}

/// A short, keyboard-first edit. A collision leaves the recorder focused,
/// and no partial shortcut exists in the tree until the final choice.
struct LeaderTreeCommandView: View {
    let tree: LeaderTree
    let command: LeaderTreeCommand
    let dismiss: () -> Void
    @State private var key = ""
    @State private var text = ""
    @State private var issue: String?
    @State private var selected: KeyAction?
    @State private var browsing = false
    @FocusState private var focus: Field?
    private enum Field { case key, name, query }

    private var recording: Bool {
        key.isEmpty && command.kind != .rename && command.kind != .changeAction
    }

    private var naming: Bool {
        command.kind == .rename || command.kind == .newGroup
    }

    private var field: Field {
        if recording { return .key }
        return naming ? .name : .query
    }

    private var parent: LeaderTree.Path {
        command.kind == .changeKey ? Array(command.path.dropLast()) : command.path
    }

    private var matches: [LeaderAction] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return LeaderAction.choices.filter { choice in
            query.isEmpty || choice.title.localizedStandardContains(query)
                || choice.action.displayName.localizedStandardContains(query)
                || category(choice.action).localizedStandardContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(command.title).font(.title3.weight(.semibold))
                Spacer()
                Text(verbatim: LeaderTree.breadcrumb(command.path + (key.isEmpty ? [] : [key])))
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            }
            if recording { recorder }
            else if naming { nameField }
            else { actionPicker }
            if let issue {
                Label {
                    Text(issue)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if !recording, !key.isEmpty {
                    Button("Change Key") {
                        key = ""
                        issue = nil
                    }
                    .accessibilityIdentifier("leader-edit-back")
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("leader-edit-cancel")
                if !recording, naming {
                    Button(command.kind == .rename ? "Rename" : "Create Group") { saveName() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("leader-edit-commit")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 400)
        .defaultFocus($focus, field)
        .task(id: field) {
            // Give the outgoing recorder a chance to relinquish first
            // responder before the new field asks for it.
            await Task.yield()
            if !Task.isCancelled { focus = field }
        }
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.applicationBundle]) { result in
            guard case let .success(url) = result else { return }
            guard let id = Bundle(url: url)?.bundleIdentifier else {
                issue = String(localized: "Choose an application with a bundle identifier.")
                return
            }
            choose(.launchApp(name: url.deletingPathExtension().lastPathComponent, bundleId: id))
        }
    }

    private var recorder: some View {
        VStack(spacing: 7) {
            Image(systemName: "keyboard").font(.system(size: 24)).foregroundStyle(Color.accentColor)
            Text("Press a key").font(.headline)
            Menu("Choose a Key") {
                ForEach(SequenceDefinition.keyChoices, id: \.self) { choice in
                    Button(ShortcutCatalog.label(choice)) { acceptKey(choice) }
                        .disabled(tree.conflict(choice, under: parent, replacing: command.kind == .changeKey ? command.path : nil) != nil)
                        .accessibilityIdentifier("leader-key-choice-\(choice)")
                }
            }
            .fixedSize()
            .accessibilityIdentifier("leader-key-list")
        }
        .padding(7)
        .frame(maxWidth: .infinity)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { focus = .key }
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .key)
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.intersection([.command, .control, .option]).isEmpty,
                  press.key != .escape, press.key != .tab else { return .ignored }
            acceptKey(press.key == .space ? "space" : press.characters.lowercased())
            return .handled
        }
        .accessibilityIdentifier("leader-key-recorder")
    }

    private func acceptKey(_ input: String) {
        let changing = command.kind == .changeKey
        issue = tree.conflict(input, under: parent, replacing: changing ? command.path : nil)
        guard issue == nil else { focus = .key; return }
        switch command.kind {
        case .changeKey: finish(tree.move(command.path, under: parent, key: input))
        case let .link(layer): finish(tree.add(.activateLayer(layer), name: layer.displayName, key: input, under: parent))
        default: key = input
        }
    }

    private var nameField: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.roundedBorder).controlSize(.large)
            .focused($focus, equals: .name)
            .onAppear {
                if command.kind == .rename { text = tree.nodes[command.path]?.row.title ?? "" }
            }
            .accessibilityIdentifier("leader-edit-name")
    }

    private func saveName() {
        if command.kind == .rename {
            tree.rename(command.path, to: text)
            dismiss()
        } else {
            finish(tree.add(.group, name: text, key: key, under: parent))
        }
    }

    private var actionPicker: some View {
        let choices = matches
        return VStack(spacing: 8) {
            TextField("Search actions", text: $text)
                .textFieldStyle(.roundedBorder).controlSize(.large)
                .focused($focus, equals: .query)
                .onAppear {
                    selected = choices.first?.action
                }
                .onChange(of: text) { selected = matches.first?.action }
                .onKeyPress(.upArrow) { step(-1, in: choices); return .handled }
                .onKeyPress(.downArrow) { step(1, in: choices); return .handled }
                .onSubmit { if let selected { choose(selected) } }
                .accessibilityIdentifier("leader-action-search")
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(choices) { choice in
                            Button {
                                choose(choice.action)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: choice.symbol).foregroundStyle(Color.accentColor).frame(width: 24)
                                    Text(choice.title)
                                    Spacer()
                                    Text(category(choice.action)).font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 9).frame(height: 32).contentShape(Rectangle())
                                .background(.tint.opacity(selected == choice.action ? 0.14 : 0), in: .rect(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("leader-action-\(choice.action.kanataOutput)")
                        }
                        if choices.isEmpty { Text("No matching actions").foregroundStyle(.secondary).padding() }
                    }
                }
                .frame(minHeight: 34, idealHeight: 238, maxHeight: 238)
                .onChange(of: selected) { if let selected { proxy.scrollTo(selected) } }
            }
            Divider()
            Button { browsing = true } label: {
                Label("Open Application…", systemImage: "app.badge.plus")
            }
            .buttonStyle(.plain).foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 10)
            .accessibilityIdentifier("leader-action-application")
        }
    }

    private func step(_ delta: Int, in choices: [LeaderAction]) {
        guard !choices.isEmpty else { return }
        let index = choices.firstIndex { $0.action == selected } ?? 0
        selected = choices[min(max(index + delta, 0), choices.count - 1)].action
    }

    private func category(_ action: KeyAction) -> String {
        switch action {
        case .keystroke("pgup"): "⇞"
        case .keystroke("pgdn"): "⇟"
        case let .keystroke(key): KeyDisplayFormatter.formatSequence(key)
        case .windowAction: String(localized: "Window")
        case .systemAction: String(localized: "System")
        default: action.displayName
        }
    }

    private func choose(_ action: KeyAction) {
        guard LeaderAction.allows(action) else {
            issue = String(localized: "Choose another application.")
            return
        }
        if command.kind == .changeAction {
            tree.assign(command.path, to: action)
            dismiss()
        } else {
            finish(tree.add(.perform(action), name: LeaderAction.title(for: action), key: key, under: parent))
        }
    }

    private func finish(_ error: String?) {
        if let error { issue = error; focus = .key }
        else { dismiss() }
    }
}
