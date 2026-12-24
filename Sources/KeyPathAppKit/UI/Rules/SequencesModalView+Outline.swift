import KeyPathRulesCore
import SwiftUI

extension SequencesModalView {
    private var insertionPath: Path {
        guard let node = tree.selected else { return [] }
        if node.canAddShortcut { return node.id }
        return tree.nodes[node.parent]?.canAddShortcut == true ? node.parent : []
    }

    private var groupPath: Path {
        var path = insertionPath
        while !path.isEmpty, tree.nodes[path]?.canAddGroup != true {
            path.removeLast()
        }
        return path
    }

    func outline(compact: Bool) -> some View {
        VStack(spacing: 0) {
            Button {
                tree.select([])
                focus = .outline
            } label: {
                HStack {
                    Label("Leader", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    Spacer()
                    Text(leaderGesture).fontWeight(.regular).lineLimit(1)
                }
                .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 12).frame(height: 30).contentShape(Rectangle())
                .background(.tint.opacity(tree.selection.isEmpty || dropTarget == [] ? 0.12 : 0), in: .rect(cornerRadius: 7))
            }
            .buttonStyle(.plain).padding(.horizontal, 9).padding(.top, 8)
            .help(leaderInstruction).accessibilityIdentifier("leader-root")
            .modifier(LeaderDropTarget(destination: [], target: $dropTarget, accept: drop))
            ScrollViewReader { proxy in
                ScrollView {
                    let items = tree.visible
                    LazyVStack(spacing: 0) {
                        ForEach(items) { node in
                            row(node)
                                .id(node.id)
                        }
                    }
                    .padding(.horizontal, 9).padding(.bottom, 10)
                    if items.isEmpty, !tree.query.isEmpty {
                        ContentUnavailableView.search(text: tree.query)
                    } else if items.isEmpty {
                        starters(compact: compact)
                    }
                }
                .onChange(of: tree.selection) { _, new in proxy.scrollTo(new) }
                // A search result can stay selected while its row moves
                // from the top of the results to deep inside the full tree.
                .onChange(of: tree.query.isEmpty) { _, cleared in
                    if cleared { proxy.scrollTo(tree.selection) }
                }
                .onAppear { proxy.scrollTo(tree.selection) }
                .focusable(interactions: .edit)
                .focusEffectDisabled()
                .focused($focus, equals: .outline)
                .onKeyPress(phases: [.down, .repeat], action: handleOutline)
                .accessibilityIdentifier("leader-outline")
            }
            Divider()
            HStack {
                Button("Add Shortcut", systemImage: "plus") { edit(.newShortcut, insertionPath) }
                    .keyboardShortcut("n")
                    .help("Add to \(LeaderTree.breadcrumb(insertionPath))")
                    .accessibilityIdentifier("leader-add-shortcut")
                Spacer()
                Button("New Group", systemImage: "folder.badge.plus") { edit(.newGroup, groupPath) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .help("Add to \(LeaderTree.breadcrumb(groupPath))")
                    .accessibilityIdentifier("leader-add-group")
            }
            .buttonStyle(.plain).foregroundStyle(Color.accentColor).padding(.horizontal, 20).frame(height: compact ? 32 : 42)
        }
        .background(.background.secondary)
    }

    private func starters(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Start with a group").font(.headline)
            if !compact {
                Text("Choose one to add it to your tree. You can change any key before saving.")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(tree.starters, id: \.keys) { starter in
                let category = ShortcutPage.category(starter.targetLayer?.kanataName ?? "")
                Button {
                    tree.insertStarter(starter)
                    focus = .outline
                } label: {
                    HStack(spacing: 10) {
                        keycap(starter.prettyKeys)
                        Image(systemName: starter.action == .group ? "doc.on.clipboard" : category.symbol)
                            .foregroundStyle(category.color).frame(width: 18)
                        Text(starter.name)
                        Spacer()
                        Image(systemName: "plus.circle").foregroundStyle(Color.accentColor)
                    }
                    .padding(.horizontal, 11).frame(height: 37).contentShape(Rectangle())
                    .background(.background, in: .rect(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("leader-starter-\(starter.prettyKeys)")
            }
            if !compact {
                Text("Or add a shortcut or group below.").font(.callout).foregroundStyle(.secondary).padding(.top, 4)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, compact ? 0 : 20)
    }

    @ViewBuilder
    private func row(_ node: LeaderTree.Node) -> some View {
        let selected = tree.selection == node.id
        let path = node.id.joined(separator: "-")
        let expanded = tree.expanded.contains(node.id)
        let filtering = !tree.query.isEmpty
        let content = HStack(spacing: 8) {
            if node.isGroup, !filtering, tree.children[node.id]?.isEmpty == false {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { tree.toggle(node.id) }
                    focus = .outline
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 16, height: 28).contentShape(Rectangle())
                }
                .accessibilityLabel(expanded ? "Collapse \(node.row.title)" : "Expand \(node.row.title)")
                .accessibilityIdentifier("leader-disclosure-\(path)")
            } else if !filtering { Color.clear.frame(width: 16, height: 1) }
            Button {
                tree.select(node.id)
                edit(.changeKey, node.id)
            } label: {
                keycap(node.row.key, selected: selected)
            }
            .disabled(!node.canEdit).help("Change key")
            .accessibilityLabel("Change key for \(node.row.title)")
            .accessibilityIdentifier("leader-key-\(path)")
            Button {
                tree.select(node.id)
                if node.isGroup { tree.expanded.insert(node.id) }
                focus = .outline
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: node.row.symbol)
                        .foregroundStyle(node.row.color).font(.system(size: 15, weight: .medium))
                        .frame(width: 21)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(node.row.title).fontWeight(node.isGroup || selected ? .semibold : .regular).lineLimit(1)
                        if filtering {
                            Text(verbatim: LeaderTree.breadcrumb(node.id)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 1)
                    if node.handwritten {
                        Image(systemName: "lock").accessibilityLabel("From config")
                    } else if node.isLink {
                        Image(systemName: "link").accessibilityLabel("Linked layer")
                    } else if node.changed {
                        Circle().fill(.tint).frame(width: 5, height: 5).accessibilityLabel("Customized")
                    }
                    if node.isGroup, !node.isLauncher {
                        Text(verbatim: "\(tree.children[node.id]?.count ?? 0)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("leader-node-\(path)")
            if selected {
                Menu { nodeMenu(node) } label: {
                    Image(systemName: "ellipsis").frame(width: 19, height: 21)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for \(node.row.title)")
                .accessibilityIdentifier("leader-actions-\(path)")
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, filtering ? 10 : CGFloat(node.parent.count) * 22 + 8)
        .padding(.trailing, 8).frame(height: filtering ? 45 : 35)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(.tint.opacity(dropTarget == node.id ? 0.24 : selected ? (scheme == .dark ? 0.26 : 0.14) : 0))
            if !filtering { connectors(node) }
        }
        .contextMenu { nodeMenu(node) }
        .modifier(LeaderDropTarget(destination: node.isGroup && !node.isLink ? node.id : nil, target: $dropTarget, accept: drop))
        if node.canEdit, !node.isMapping {
            content.draggable(dragToken + ":" + node.id.joined(separator: " "))
        } else {
            content
        }
    }

    @ViewBuilder
    private func connectors(_ node: LeaderTree.Node) -> some View {
        if !node.parent.isEmpty {
            let depth = node.parent.count
            let continues = node.parent.indices.map { index in
                let parent = Array(node.id.prefix(index + 1))
                return tree.children[parent]?.last?.id != Array(node.id.prefix(index + 2))
            }
            Canvas { context, size in
                var lines = SwiftUI.Path()
                for (index, more) in continues.enumerated() {
                    let x = CGFloat(index) * 22 + 16
                    if more || index == depth - 1 {
                        lines.move(to: CGPoint(x: x, y: 0))
                        lines.addLine(to: CGPoint(x: x, y: more ? size.height : size.height / 2))
                    }
                    if index == depth - 1 {
                        lines.move(to: CGPoint(x: x, y: size.height / 2))
                        lines.addLine(to: CGPoint(x: x + (node.isGroup ? 12 : 31), y: size.height / 2))
                    }
                }
                context.stroke(lines, with: .color(.secondary.opacity(0.33)), lineWidth: 1)
            }
            .accessibilityHidden(true)
        }
    }

    func keycap(_ key: String, selected: Bool = false) -> some View {
        let width = CGFloat(min(56, max(26, key.count * 8 + 10)))
        return Text(verbatim: key).font(.system(size: 12, weight: .semibold, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 5)
            .frame(width: width, height: 22)
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .background(scheme == .dark ? Color.white.opacity(0.1) : Color.white.opacity(0.9), in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? Color.accentColor.opacity(0.6) : .secondary.opacity(0.25)))
    }

    private func handleOutline(_ key: SwiftUI.KeyPress) -> SwiftUI.KeyPress.Result {
        guard key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
        let path = tree.selection
        switch key.key {
        case .upArrow: tree.moveCursor(by: -1)
        case .downArrow: tree.moveCursor(by: 1)
        case .leftArrow:
            if tree.expanded.contains(path) { tree.toggle(path) }
            else { tree.selection = Array(path.dropLast()) }
        case .rightArrow:
            if let first = tree.children[path]?.first {
                if path.isEmpty || tree.expanded.contains(path) { tree.selection = first.id }
                else { tree.toggle(path) }
            }
        case .return:
            if let node = tree.selected {
                if node.canChangeAction { edit(.changeAction, path) }
                else if node.isGroup { tree.toggle(path) }
            }
        case .delete where key.phase == .down:
            if let node = tree.selected, node.canEdit { remove(node) }
        default: return .ignored
        }
        return .handled
    }

    @ViewBuilder
    func addMenu(under parent: Path) -> some View {
        Button("Add Shortcut…", systemImage: "plus") { edit(.newShortcut, parent) }
            .accessibilityIdentifier("leader-menu-add-shortcut")
        if parent.isEmpty || tree.nodes[parent]?.canAddGroup == true {
            Button("New Group…", systemImage: "folder.badge.plus") { edit(.newGroup, parent) }
                .accessibilityIdentifier("leader-menu-add-group")
        }
        if tree.nodes[parent]?.isLink != true, !tree.layers.isEmpty {
            Menu("Link Layer", systemImage: "link") {
                ForEach(tree.layers, id: \.self) { layer in
                    Button(layer.displayName) { edit(.link(layer), parent) }
                        .accessibilityIdentifier("leader-link-\(layer.kanataName)")
                }
            }
            .accessibilityIdentifier("leader-menu-link")
        }
    }

    @ViewBuilder
    func nodeMenu(_ node: LeaderTree.Node) -> some View {
        if node.canAddShortcut {
            addMenu(under: node.id)
            Divider()
        }
        if node.canEdit {
            if node.canChangeAction {
                Button("Change Action…") { edit(.changeAction, node.id) }
                    .accessibilityIdentifier("leader-menu-change-action")
            }
            Button("Change Key…") { edit(.changeKey, node.id) }
                .accessibilityIdentifier("leader-menu-change-key")
            if !node.isMapping {
                Button("Rename…") { edit(.rename, node.id) }
                    .accessibilityIdentifier("leader-menu-rename")
                moveMenu(node)
            }
            if node.isLink, node.changed {
                Button("Restore Linked Shortcuts") { tree.restoreLink(node.id) }
                    .accessibilityIdentifier("leader-menu-restore")
            }
            Divider()
            Button("Remove", role: .destructive) { remove(node) }
                .accessibilityIdentifier("leader-menu-remove")
        } else if !node.canAddShortcut {
            Text("Read-only")
        }
    }

    @ViewBuilder
    func moveMenu(_ node: LeaderTree.Node) -> some View {
        let groups = tree.nodes.values.filter {
            $0.isGroup && !$0.isLink && !$0.id.starts(with: node.id) && $0.id != node.parent
        }.sorted { $0.id.lexicographicallyPrecedes($1.id) }
        if !node.parent.isEmpty || !groups.isEmpty {
            Menu("Move To") {
                if !node.parent.isEmpty {
                    Button("Leader") { notice = tree.move(node.id, under: [], key: node.key) }
                        .accessibilityIdentifier("leader-move-root")
                }
                ForEach(groups) { group in
                    Button("\(group.row.title)  ·  \(LeaderTree.breadcrumb(group.id))") {
                        notice = tree.move(node.id, under: group.id, key: node.key)
                    }
                    .accessibilityIdentifier("leader-move-\(group.id.joined(separator: "-"))")
                }
            }
            .accessibilityIdentifier("leader-move")
        }
    }

    func remove(_ node: LeaderTree.Node) {
        if node.isGroup, tree.children[node.id]?.isEmpty == false { pendingDelete = node }
        else { tree.remove(node.id) }
    }

    private func drop(_ values: [String], _ destination: Path) -> Bool {
        guard let value = values.first, value.hasPrefix(dragToken + ":") else { return false }
        let path = value.dropFirst(dragToken.count + 1).split(separator: " ").map(String.init)
        guard let key = path.last else { return false }
        notice = tree.move(path, under: destination, key: key)
        return notice == nil
    }
}

private struct LeaderDropTarget: ViewModifier {
    let destination: LeaderTree.Path?
    @Binding var target: LeaderTree.Path?
    let accept: ([String], LeaderTree.Path) -> Bool

    func body(content: Content) -> some View {
        if let destination {
            content.dropDestination(for: String.self) { values, _ in
                accept(values, destination)
            } isTargeted: { active in
                target = active ? destination : nil
            }
        } else { content }
    }
}
