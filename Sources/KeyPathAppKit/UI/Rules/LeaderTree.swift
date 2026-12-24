import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// One in-memory transaction. The only value saved is SequencesConfig. Neither
/// the outline nor its rehearsal mode ever sends events to the running engine.
@MainActor @Observable
final class LeaderTree {
    typealias Path = [String]

    struct Node: Identifiable {
        let id: Path
        var row: ShortcutPage.Row
        var definition: SequenceDefinition?
        var owner: String?
        var ownerID: UUID?
        var action: KeyAction?
        var handwritten = false
        var isMapping = false
        var changed = false

        var key: String {
            id.last ?? ""
        }

        var parent: Path {
            Array(id.dropLast())
        }

        var isGroup: Bool {
            row.opensList
        }

        var isLink: Bool {
            definition?.targetLayer != nil
        }

        var canEdit: Bool {
            !handwritten && SequenceDefinition.keyChoices.contains(key)
        }

        var isLauncher: Bool {
            definition?.targetLayer?.kanataName == "launcher"
        }

        var canAddShortcut: Bool {
            isGroup && !isLauncher && (isLink || id.count < 5)
        }

        var canAddGroup: Bool {
            isGroup && !isLink && id.count < 4
        }

        var canChangeAction: Bool {
            canEdit && !isGroup && !isLink
        }
    }

    private struct Snapshot {
        let config: SequencesConfig
        let selected: Path
        let expanded: Set<Path>
    }

    private let collections: [RuleCollection]
    private let defaults: UserDefaults
    private let initial: SequencesConfig
    let layers: [RuleCollectionLayer]
    private var manual: [KanataDefseqParser.ParsedSequence] = []
    private var history: [Snapshot] = []
    private var future: [Snapshot] = []
    private(set) var config: SequencesConfig
    private(set) var nodes: [Path: Node] = [:]
    private(set) var children: [Path: [Node]] = [:]
    private var inherited: [Path: Set<String>] = [:]
    private(set) var problem: String?
    var selection: Path = []
    var expanded: Set<Path> = []
    var search = ""

    init(config: SequencesConfig, saved: SequencesConfig? = nil, collections: [RuleCollection], defaults: UserDefaults = .standard) {
        initial = saved ?? config
        self.config = config
        self.defaults = defaults
        self.collections = collections
        layers = KanataConfiguration.sequenceLayers(in: collections).sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        rebuild()
        if let first = nodes[["n"]] ?? children[[]]?.first {
            if first.isGroup { expanded.insert(first.id) }
            selection = nodes[first.id + ["h"]]?.id ?? first.id
        }
    }

    var selected: Node? {
        nodes[selection]
    }

    var dirty: Bool {
        config != initial
    }

    var canUndo: Bool {
        !history.isEmpty
    }

    var canRedo: Bool {
        !future.isEmpty
    }

    var query: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func breadcrumb(_ path: Path) -> String {
        ([String(localized: "Leader")] + path.map(ShortcutCatalog.label)).joined(separator: "  ›  ")
    }

    func showHandwritten(_ paths: [KanataDefseqParser.ParsedSequence]) {
        manual = paths
        rebuild()
    }

    private func rebuild() {
        var projected: [Path: Node] = [:]
        var originals: [Path: Set<String>] = [:]
        let catalog = ShortcutCatalog(collections: collections, editing: config, defaults: defaults)
        for item in config.sequences where !item.keys.isEmpty {
            let path = item.keys.map(SequenceDefinition.keyChoice)
            let category = ShortcutPage.category(item.targetLayer?.kanataName ?? "")
            var row = ShortcutPage.Row(key: ShortcutCatalog.label(path.last ?? ""), title: item.name,
                                       symbol: category.symbol, color: category.color, opensList: true)
            var action: KeyAction?
            switch item.action {
            case .group:
                row.symbol = "folder"
            case let .perform(output):
                action = output
                row.symbol = ShortcutCatalog.symbol(for: output)
                row.opensList = false
            case .activateLayer:
                // Quick Launcher takes over with its own grid.
                row.opensList = item.targetLayer?.kanataName != "launcher"
            }
            projected[path] = Node(id: path, row: row, definition: item, action: action, changed: !item.bindings.isEmpty)
            guard let layer = item.destinationLayer, let base = item.targetLayer?.kanataName else { continue }
            originals[path] = Set(catalog.actions(for: base).keys.map(SequenceDefinition.keyChoice))
            for (input, label) in catalog.actions(for: layer) {
                let key = SequenceDefinition.keyChoice(for: input)
                let child = path + [key]
                let symbol = label.symbol ?? ShortcutPage.icon(for: label.title, fallback: category.symbol)
                let cap = ShortcutCatalog.label(key)
                let shortcut = ShortcutPage.Row(key: cap, title: label.title,
                                                symbol: symbol, color: category.color, detail: label.detail(for: cap))
                projected[child] = Node(id: child, row: shortcut, owner: label.owner, ownerID: label.ownerID, action: label.action,
                                        isMapping: true, changed: item.bindings[SequenceDefinition.sourceKey(key)] != nil)
            }
        }
        for item in manual where !item.keys.isEmpty {
            let path = item.keys.map { $0.contains("(") ? $0 : SequenceDefinition.keyChoice(for: $0) }
            guard projected[path] == nil else { continue }
            let row = ShortcutPage.Row(key: ShortcutCatalog.label(path.last ?? ""), title: item.name,
                                       symbol: "doc.text", color: .secondary)
            projected[path] = Node(id: path, row: row, handwritten: true)
        }
        // Imported flat paths can share an unnamed ancestor. Name it lazily
        // when the user edits it instead of rewriting anything on open.
        for path in Array(projected.keys) {
            var parent = Array(path.dropLast())
            while let key = parent.last, projected[parent] == nil {
                let row = ShortcutPage.Row(key: ShortcutCatalog.label(key), title: String(localized: "Shortcuts"),
                                           symbol: "folder", color: .indigo, opensList: true)
                projected[parent] = Node(id: parent, row: row)
                parent.removeLast()
            }
        }
        for path in projected.values.filter(\.handwritten).map(\.parent) {
            var prefix = path
            while !prefix.isEmpty {
                projected[prefix]?.handwritten = true
                prefix.removeLast()
            }
        }
        nodes = projected
        inherited = originals
        children = Dictionary(grouping: projected.values, by: \.parent).mapValues {
            $0.sorted { $0.key < $1.key }
        }
        problem = validate()
    }

    private func validate() -> String? {
        if let first = config.detectConflicts().first { return first.description }
        let prefixes = Set(config.destinations.flatMap { item in
            let path = item.kanataKeys
            return path.indices.map { Array(path.prefix($0)) }
        })
        let handwritten = manual.map { $0.keys.map { $0.contains("(") ? $0 : SequenceDefinition.sourceKey($0) } }
        for item in config.sequences {
            guard item.isValid else { return String(localized: "Check the name, keys and action for \(item.prettyKeys).") }
            let path = item.keys.map(SequenceDefinition.keyChoice)
            if let layer = item.targetLayer {
                guard layers.contains(layer) else {
                    return String(localized: "Enable \(layer.displayName) in Rules to use the link at \(item.prettyKeys).")
                }
                if !item.bindings.isEmpty, children[path]?.isEmpty != false {
                    return String(localized: "Add a shortcut to \(item.name) or remove the link.")
                }
            }
            if item.action == .group {
                if !prefixes.contains(item.kanataKeys) {
                    return String(localized: "Add a shortcut to \(item.name) before saving.")
                }
            } else if handwritten.contains(where: { $0.starts(with: item.kanataKeys) || item.kanataKeys.starts(with: $0) }) {
                return String(localized: "\(item.prettyKeys) overlaps a handwritten shortcut. Choose a different path.")
            }
        }
        return nil
    }

    var visible: [Node] {
        let filter = query
        var result: [Node] = []
        func visit(_ parent: Path) {
            for node in children[parent] ?? [] {
                if filter.isEmpty || matches(node, filter) { result.append(node) }
                if node.isGroup, !filter.isEmpty || expanded.contains(node.id) { visit(node.id) }
            }
        }
        visit([])
        return result
    }

    private func matches(_ node: Node, _ filter: String) -> Bool {
        let labels = node.id.indices.map { nodes[Array(node.id[...$0])]?.row.title ?? "" }
        let keys = filter.components(separatedBy: CharacterSet(charactersIn: " →")).joined().lowercased()
        return (!keys.isEmpty && node.id.joined().contains(keys))
            || (labels + [node.owner, node.row.detail, node.action?.displayName].compactMap { $0 })
            .joined(separator: " ").localizedStandardContains(filter)
    }

    func select(_ path: Path) {
        search = ""
        selection = path
        for length in 1 ..< max(1, path.count) {
            expanded.insert(Array(path.prefix(length)))
        }
    }

    func toggle(_ path: Path) {
        if expanded.remove(path) == nil { expanded.insert(path) }
        else if selection.starts(with: path) { selection = path }
    }

    func moveCursor(by delta: Int) {
        let items = visible
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == selection } ?? (delta < 0 ? items.count : -1)
        selection = items[min(max(0, index + delta), items.count - 1)].id
    }

    func page(at path: Path, focused: Path?) -> ShortcutPage {
        let items = children[path] ?? []
        var page = ShortcutPage()
        page.id = path.joined(separator: " ")
        page.depth = path.count
        page.rows = items.map(\.row)
        page.selection = items.firstIndex { $0.id == focused }
        return page
    }

    /// Find other references to this source slot, including remapped keys.
    func otherUses(of node: Node) -> [Node] {
        guard node.isMapping, node.owner != nil else { return [] }
        func source(_ row: Node) -> String? {
            guard let link = nodes[row.parent]?.definition, let layer = link.targetLayer else { return nil }
            var key = SequenceDefinition.sourceKey(row.key)
            if case let .original(old) = link.bindings[key] { key = old }
            return layer.kanataName + " " + key
        }
        let key = source(node)
        return nodes.values.filter { $0.id != node.id && $0.owner != nil && source($0) == key }
            .sorted { $0.id.lexicographicallyPrecedes($1.id) }
    }

    var starters: [SequenceDefinition] {
        var links = SequencesConfig.defaultPresets.sequences.filter { $0.targetLayer.map(layers.contains) == true }
        links.insert(.init(name: String(localized: "Editing"), keys: ["e"], action: .group), at: 0)
        return links.sorted { $0.keys.lexicographicallyPrecedes($1.keys) }
    }

    func insertStarter(_ item: SequenceDefinition) {
        guard nodes[item.keys] == nil else { return }
        var next = config
        next.sequences.append(item)
        if item.action == .group {
            for key in ["c", "v", "z"] {
                let action = KeyAction.keystroke(key: "M-" + key)
                next.sequences.append(.init(name: LeaderAction.title(for: action), keys: item.keys + [key], action: .perform(action)))
            }
        }
        commit(next, selecting: item.keys)
    }

    private var snapshot: Snapshot {
        Snapshot(config: config, selected: selection, expanded: expanded)
    }

    private func restore(_ value: Snapshot) {
        config = value.config
        expanded = value.expanded
        rebuild()
        select(value.selected)
    }

    func undo() {
        guard let previous = history.popLast() else { return }
        future.append(snapshot)
        restore(previous)
    }

    func redo() {
        guard let next = future.popLast() else { return }
        history.append(snapshot)
        restore(next)
    }

    private func commit(_ proposed: SequencesConfig, selecting path: Path) {
        guard proposed != config else { return }
        history.append(snapshot)
        future.removeAll()
        config = proposed
        // When the last managed child leaves a mixed branch, its locked
        // parent is now supplied entirely by the handwritten config.
        if !manual.isEmpty {
            let managed = proposed.destinations.map { $0.keys.map(SequenceDefinition.keyChoice) }
            config.sequences.removeAll { item in
                guard item.action == .group else { return false }
                let prefix = item.keys.map(SequenceDefinition.keyChoice)
                return nodes[prefix]?.handwritten == true && !managed.contains { $0.starts(with: prefix) }
            }
        }
        rebuild()
        expanded = expanded.filter { nodes[$0]?.isGroup == true }
        var target = path
        while !target.isEmpty, nodes[target] == nil {
            target.removeLast()
        }
        select(target)
        if selected?.isGroup == true { expanded.insert(target) }
    }

    func setPause(_ milliseconds: Int) {
        var next = config
        next.globalTimeout = milliseconds
        if next.isValidTimeout { commit(next, selecting: selection) }
    }
}

// MARK: - Editing

extension LeaderTree {
    private func invalid(_ message: LocalizedStringResource) -> String {
        String(localized: message)
    }

    func conflict(_ key: String, under parent: Path, replacing old: Path? = nil) -> String? {
        guard SequenceDefinition.keyChoices.contains(key) else {
            return invalid("Use a letter, number, Space or a punctuation key from the list.")
        }
        if let taken = nodes[parent + [key]], taken.id != old {
            return invalid("\(ShortcutCatalog.label(key)) already belongs to \(taken.row.title). Try another key.")
        }
        return nil
    }

    @discardableResult
    func add(_ action: SequenceAction, name: String, key: String, under parent: Path) -> String? {
        if let conflict = conflict(key, under: parent) { return conflict }
        let path = parent + [key]
        var next = config
        if let node = nodes[parent], node.isLink {
            guard node.canAddShortcut, case let .perform(output) = action, LeaderAction.allows(output),
                  let index = next.index(at: parent) else { return invalid("Choose a shortcut for this linked layer.") }
            let input = SequenceDefinition.sourceKey(key)
            next.sequences[index].bindings[input] = .perform(output)
        } else {
            guard parent.isEmpty || nodes[parent]?.canAddShortcut == true else { return invalid("Choose a group.") }
            let item = SequenceDefinition(name: name.trimmingCharacters(in: .whitespacesAndNewlines), keys: path, action: action)
            guard item.isValid else { return invalid("Use a name and a path of up to five keys, including the final shortcut.") }
            next.sequences.append(item)
        }
        commit(next, selecting: path)
        return nil
    }

    func rename(_ path: Path, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let node = nodes[path], node.canEdit, !node.isMapping else { return }
        var next = config
        if let index = next.index(at: path) {
            next.sequences[index].name = clean
        } else if node.isGroup {
            next.sequences.append(.init(name: clean, keys: path, action: .group))
        }
        commit(next, selecting: path)
    }

    func link(_ path: Path, to layer: RuleCollectionLayer) {
        guard let node = nodes[path], node.canEdit, node.isLink, !node.changed, layers.contains(layer),
              let index = config.index(at: path) else { return }
        var next = config
        let old = next.sequences[index]
        if old.name == old.targetLayer?.displayName || SequencesConfig.defaultPresets.sequences.contains(where: { $0.id == old.id && $0.name == old.name }) {
            next.sequences[index].name = layer.displayName
        }
        next.sequences[index].action = .activateLayer(layer)
        next.sequences[index].description = nil
        commit(next, selecting: path)
    }

    func assign(_ path: Path, to action: KeyAction) {
        guard let node = nodes[path], node.canChangeAction, LeaderAction.allows(action) else { return }
        var next = config
        if node.isMapping, let index = next.index(at: node.parent) {
            next.sequences[index].bindings[SequenceDefinition.sourceKey(node.key)] = .perform(action)
        } else if let index = next.index(at: path) {
            if let old = node.action, node.row.title == LeaderAction.title(for: old) {
                next.sequences[index].name = LeaderAction.title(for: action)
            }
            next.sequences[index].action = .perform(action)
        }
        commit(next, selecting: path)
    }

    /// A leaf inherited from a shared layer can change keys within that
    /// link. Moving a normal group rewrites every managed descendant together.
    @discardableResult
    func move(_ source: Path, under parent: Path, key: String) -> String? {
        guard let node = nodes[source], node.canEdit else { return invalid("This path is read-only.") }
        let target = parent + [key]
        if source == target { return nil }
        if let conflict = conflict(key, under: parent) { return conflict }
        guard !parent.starts(with: source) else { return invalid("A group can’t move inside itself.") }
        var next = config
        if node.isMapping {
            guard parent == node.parent, let index = next.index(at: parent) else {
                return invalid("This shortcut belongs to a linked layer. Change its key within that layer.")
            }
            let old = SequenceDefinition.sourceKey(node.key)
            let new = SequenceDefinition.sourceKey(key)
            let value = next.sequences[index].bindings[old] ?? .original(old)
            next.sequences[index].bindings[old] = inherited[parent]?.contains(node.key) == true ? .omit : nil
            next.sequences[index].bindings[new] = value == .original(new) ? nil : value
        } else {
            guard parent.isEmpty || (nodes[parent]?.isGroup == true && nodes[parent]?.isLink == false) else {
                return invalid("Choose a group that isn’t a linked layer.")
            }
            for index in next.sequences.indices {
                let path = next.sequences[index].keys.map(SequenceDefinition.keyChoice)
                guard path.starts(with: source) else { continue }
                next.sequences[index].keys = target + path.dropFirst(source.count)
                if !next.sequences[index].isValid { return invalid("That move would exceed five keys.") }
            }
        }
        commit(next, selecting: target)
        return nil
    }

    func remove(_ path: Path) {
        guard let node = nodes[path], node.canEdit else { return }
        var next = config
        if node.isMapping, let index = next.index(at: node.parent) {
            let key = SequenceDefinition.sourceKey(node.key)
            next.sequences[index].bindings[key] = inherited[node.parent]?.contains(node.key) == true ? .omit : nil
        } else {
            next.sequences.removeAll { $0.keys.map(SequenceDefinition.keyChoice).starts(with: path) }
        }
        commit(next, selecting: node.parent)
    }

    func restoreLink(_ path: Path) {
        guard let node = nodes[path], node.canEdit, node.isLink, let index = config.index(at: path) else { return }
        var next = config
        next.sequences[index].bindings = [:]
        commit(next, selecting: path)
    }
}

private extension SequencesConfig {
    func index(at path: [String]) -> Int? {
        sequences.firstIndex { $0.keys.map(SequenceDefinition.keyChoice) == path }
    }
}
