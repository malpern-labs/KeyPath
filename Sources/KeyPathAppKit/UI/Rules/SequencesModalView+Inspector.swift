import KeyPathRulesCore
import SwiftUI

/// Practice navigates the editor projection. It has no reference to an
/// executor, the app's keyboard capture service or the engine socket.
@MainActor
struct LeaderRehearsal {
    var prefix: LeaderTree.Path = []
    var cursor: LeaderTree.Path?
    var completed: LeaderTree.Path?
    var invalid = false
    var current: LeaderTree.Path {
        completed ?? prefix
    }

    mutating func choose(_ node: LeaderTree.Node) {
        invalid = false
        if node.isGroup, !node.isLauncher {
            prefix = node.id
            cursor = nil
            completed = nil
        } else {
            prefix = node.parent
            cursor = node.id
            completed = node.id
        }
    }

    mutating func type(_ key: String, in tree: LeaderTree) {
        if completed != nil { self = Self() }
        if let node = tree.nodes[prefix + [key]] { choose(node) }
        else { invalid = true }
    }

    mutating func step(_ delta: Int, in tree: LeaderTree) {
        let rows = tree.children[prefix] ?? []
        guard !rows.isEmpty else { return }
        let old = rows.firstIndex { $0.id == cursor } ?? (delta > 0 ? -1 : rows.count)
        cursor = rows[(old + delta + rows.count) % rows.count].id
        invalid = false
        completed = nil
    }

    mutating func back() {
        invalid = false
        completed = nil
        cursor = prefix.isEmpty ? nil : prefix
        if !prefix.isEmpty { prefix.removeLast() }
    }
}

extension SequencesModalView {
    var inspector: some View {
        GeometryReader { geometry in
            // Keep the controls and preview reachable on a short display.
            let compact = practice != nil && geometry.size.height < 330
            let height = max(compact ? 156 : 330, geometry.size.height)
            ScrollView {
                inspectorContent(compact: compact)
                    .frame(height: height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func inspectorContent(compact: Bool) -> some View {
        VStack(spacing: 0) {
            preview(compact: compact)
            if let practice {
                practiceResult(practice, compact: compact)
                    .focusable(interactions: .edit)
                    .focusEffectDisabled()
                    .focused($focus, equals: .practice)
                    .accessibilityIdentifier("leader-practice-input")
            } else if let node = tree.selected {
                details(node)
            } else {
                rootDetails
            }
        }
    }

    private func preview(compact: Bool) -> some View {
        let prefix = practice?.prefix ?? (tree.selected?.isGroup == true ? tree.selection : tree.selected?.parent ?? [])
        let current = practice == nil ? tree.selection : practice?.cursor
        let page = tree.page(at: prefix, focused: current)
        return ZStack {
            LeaderBackdrop()
            if page.rows.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: tree.nodes[prefix]?.isLauncher == true ? "square.grid.2x2" : "folder.badge.plus")
                        .font(.system(size: 27, weight: .medium)).accessibilityHidden(true)
                    if tree.nodes[prefix]?.isLauncher == true {
                        Text("Quick Launcher")
                    } else if prefix.isEmpty {
                        Text("Your shortcuts will appear here")
                    } else { Text("This group is empty") }
                }
                .font(.headline).padding(20)
                .background(.regularMaterial, in: .rect(cornerRadius: 15))
            } else {
                GeometryReader { layout in
                    ShortcutHUDView(page: page, previewSize: layout.size) { index in
                        guard let items = tree.children[prefix], items.indices.contains(index) else { return }
                        let item = items[index]
                        if practice != nil {
                            practice?.choose(item)
                            focus = .practice
                        } else {
                            tree.select(item.id)
                            if item.isGroup { tree.expanded.insert(item.id) }
                            focus = .outline
                        }
                    }
                    .shadow(color: .black.opacity(0.17), radius: 17, y: 9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: 14))
        .padding(.horizontal, 20).padding(.top, compact ? 8 : 17).padding(.bottom, compact ? 4 : 12)
    }

    private var rootDetails: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Leader").font(.title3.weight(.semibold))
            Text(leaderInstruction).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Leader Key in Rules") { onOpenRule(RuleCollectionIdentifier.leaderKey.uuidString) }
                    .disabled(tree.dirty)
                    .help("Save or discard your edits before leaving the tree.")
                    .accessibilityIdentifier("leader-open-rule")
                Spacer()
                Menu("Add under Leader") { addMenu(under: []) }
                    .fixedSize()
                    .accessibilityIdentifier("leader-root-add")
            }
        }
        .padding(.horizontal, 23).frame(height: 160, alignment: .top)
    }

    private func details(_ node: LeaderTree.Node) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: node.row.symbol).font(.title3.weight(.medium)).foregroundStyle(node.row.color)
                Text(node.row.title).font(.title3.weight(.semibold)).lineLimit(1)
                Spacer()
                if node.canEdit, !node.isMapping {
                    Button("Rename", systemImage: "pencil") { edit(.rename, node.id) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Rename").accessibilityIdentifier("leader-rename")
                }
                Menu { nodeMenu(node) } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Shortcut actions").accessibilityIdentifier("leader-detail-actions")
            }
            VStack(spacing: 0) {
                HStack {
                    Text("Key").foregroundStyle(.secondary)
                    Spacer()
                    Button { edit(.changeKey, node.id) } label: {
                        HStack(spacing: 7) {
                            keycap(node.row.key)
                            if node.canEdit { editMark }
                        }
                    }
                    .buttonStyle(.plain).disabled(!node.canEdit)
                    .accessibilityLabel("Change key").accessibilityIdentifier("leader-detail-key")
                }
                .frame(height: 34)
                Divider()
                detailAction(node).frame(height: 34)
            }
            .padding(.horizontal, 11)
            .background(.quaternary.opacity(0.48), in: .rect(cornerRadius: 9))
            origin(node)
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(2)
        }
        .padding(.horizontal, 23).frame(height: 160, alignment: .top)
    }

    private var editMark: some View {
        Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
    }

    private func detailAction(_ node: LeaderTree.Node) -> some View {
        HStack {
            if let layer = node.definition?.targetLayer {
                Text("Linked Layer").foregroundStyle(.secondary)
                Spacer()
                Menu(layer.displayName) {
                    ForEach(tree.layers, id: \.self) { target in
                        Button(target.displayName) { tree.link(node.id, to: target) }
                            .accessibilityIdentifier("leader-layer-\(target.kanataName)")
                    }
                }
                .fixedSize().disabled(node.changed || !node.canEdit)
                .help(node.changed ? "Restore the linked shortcuts before switching layers." : "Change linked layer")
                .accessibilityIdentifier("sequences-modal-layer-picker")
            } else if node.isGroup {
                Text("Shortcuts").foregroundStyle(.secondary)
                Spacer()
                if node.canAddShortcut {
                    Menu("Add to Group") { addMenu(under: node.id) }
                        .fixedSize().accessibilityIdentifier("leader-add-in-group")
                }
            } else {
                Text("Action").foregroundStyle(.secondary)
                Spacer()
                Button {
                    edit(.changeAction, node.id)
                } label: {
                    HStack(spacing: 7) {
                        Text(node.action.map(LeaderAction.title) ?? node.row.title).lineLimit(1)
                        if node.canChangeAction { editMark }
                    }
                }
                .buttonStyle(.plain).disabled(!node.canChangeAction)
                .keyboardShortcut("k").help("Change action (⌘K)")
                .accessibilityIdentifier("leader-detail-action")
            }
        }
    }

    @ViewBuilder
    private func origin(_ node: LeaderTree.Node) -> some View {
        if node.handwritten {
            Label(node.isGroup ? "Contains a handwritten shortcut. This group stays in place." : "Handwritten in keypath.kbd. Read-only here.", systemImage: "lock")
        } else if node.isLauncher {
            openRule("Edit Quick Launcher in Rules", target: RuleCollectionIdentifier.launcher.uuidString)
        } else if node.changed, node.isLink {
            Button("Restore Linked Shortcuts") { tree.restoreLink(node.id) }
                .buttonStyle(.link).accessibilityIdentifier("leader-restore-link")
        } else if let owner = node.owner, let ownerID = node.ownerID {
            HStack {
                let others = tree.otherUses(of: node)
                if others.isEmpty {
                    Text("Edits only affect this path.")
                } else {
                    Menu("Also used by…") {
                        ForEach(others) { other in
                            Button(LeaderTree.breadcrumb(other.id)) { tree.select(other.id) }
                                .accessibilityIdentifier("leader-sibling-\(other.id.joined(separator: "-"))")
                        }
                    }
                    .fixedSize().accessibilityIdentifier("leader-other-uses")
                    .help("Edits only affect this path.")
                }
                Spacer()
                openRule("Open Shared Rule", target: ownerID.uuidString)
                    .help(tree.dirty ? "Save or discard your edits before opening the shared rule." : "Open \(owner)")
            }
        } else if node.isMapping || node.isLink {
            Text("Edits here only affect this path. Other ways to use the layer stay the same.")
        } else {
            Text(leaderInstruction)
        }
    }

    private func openRule(_ title: LocalizedStringKey, target: String) -> some View {
        Button(title) { onOpenRule(target) }
            .buttonStyle(.link).disabled(tree.dirty)
            .help("Save or discard your edits before opening the shared rule.")
            .accessibilityIdentifier("leader-open-shared-rule")
    }

    func togglePractice() {
        practice = practice == nil ? LeaderRehearsal() : nil
    }

    private func practiceResult(_ session: LeaderRehearsal, compact: Bool) -> some View {
        VStack(spacing: compact ? 2 : 12) {
            if let path = session.completed, let node = tree.nodes[path] {
                Label {
                    Text(node.row.title).lineLimit(1)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                .font(compact ? .headline : .title2.weight(.semibold))
                if !compact { Text("Matched. Type another path to try again.") }
            } else if session.invalid {
                Label("No shortcut here. Try one of the keys above.", systemImage: "exclamationmark.circle")
            } else {
                if !compact { Text("Try a shortcut").font(.title2.weight(.semibold)) }
                Text("Start after Leader. Type the keys or use the arrows and Return.")
                    .font(compact ? .callout : .body)
            }
            Text("Practice runs no actions. Press Esc to finish.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).padding(.horizontal, 26)
        .frame(maxWidth: .infinity).frame(height: compact ? 48 : 160).contentShape(Rectangle())
        .onTapGesture { focus = .practice }
    }

    func rehearse(_ press: SwiftUI.KeyPress) -> SwiftUI.KeyPress.Result {
        guard press.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
        switch press.key {
        case .escape: togglePractice()
        case .upArrow: practice?.step(-1, in: tree)
        case .downArrow: practice?.step(1, in: tree)
        case .delete, .leftArrow: practice?.back()
        case .return, .rightArrow:
            if let path = practice?.cursor ?? tree.children[practice?.prefix ?? []]?.first?.id,
               let node = tree.nodes[path] { practice?.choose(node) }
        default: practice?.type(press.key == .space ? "space" : press.characters.lowercased(), in: tree)
        }
        return .handled
    }
}

/// A small adaptive desktop behind the real HUD.
private struct LeaderBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let sky = dark ? [Color(hex: "222246"), Color(hex: "5C538A"), Color(hex: "BA7B88")]
            : [Color(hex: "879EE8"), Color(hex: "CAC9F9"), Color(hex: "FFDBBD")]
        LinearGradient(colors: sky, startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Canvas { context, size in
                    let w = size.width, h = size.height
                    let hills = dark ? ["6561A1", "49457F", "373563", "262743"] : ["9699DF", "7B89D1", "667BC7", "5169B4"]
                    for (index, color) in hills.enumerated() {
                        let level = h * (0.45 + Double(index) * 0.13)
                        let offset = h * (index.isMultiple(of: 2) ? 0.24 : -0.16)
                        var shape = SwiftUI.Path()
                        shape.move(to: CGPoint(x: 0, y: level + offset))
                        shape.addCurve(to: CGPoint(x: w, y: level - offset),
                                       control1: CGPoint(x: w * 0.35, y: level - offset),
                                       control2: CGPoint(x: w * 0.62, y: level + offset))
                        shape.addLine(to: CGPoint(x: w, y: h))
                        shape.addLine(to: CGPoint(x: 0, y: h))
                        shape.closeSubpath()
                        context.fill(shape, with: .color(Color(hex: color).opacity(0.75)))
                    }
                }
            }
            .accessibilityHidden(true)
    }
}
