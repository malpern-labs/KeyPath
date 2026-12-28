import AppKit
@testable import KeyPathAppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI
import XCTest

@MainActor
final class LeaderTreeTests: XCTestCase {
    private let copy = KeyAction.keystroke(key: "M-c")
    private let up = KeyAction.keystroke(key: "up")

    private var nav: RuleCollection {
        RuleCollection(name: "Fixture", summary: "", category: .navigation, mappings: [
            KeyMapping(input: "h", action: .keystroke(key: "left"), description: "Move Left"),
            KeyMapping(input: "j", action: .keystroke(key: "down"), description: "Move Down"),
        ], targetLayer: .navigation)
    }

    private func makeTree(_ paths: [SequenceDefinition] = []) throws -> LeaderTree {
        let fixture = try ContextHUDPreferenceFixture()
        addTeardownBlock { @MainActor in fixture.remove() }
        return LeaderTree(config: .init(sequences: paths), collections: [nav], defaults: fixture.defaults)
    }

    /// Give SwiftUI a key window without showing it, activating the test
    /// process, or sending a keystroke to the system.
    private final class EditorWindow: NSWindow {
        override var isKeyWindow: Bool {
            true
        }

        var onFocus: (() -> Void)?

        override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
            let result = super.makeFirstResponder(responder)
            if result, let text = firstResponder as? NSTextView, text.isFieldEditor {
                onFocus?()
                onFocus = nil
            }
            return result
        }
    }

    func testFindKeepsKeyboardFocusAfterLeavingTheOutline() async throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let editor = SequencesModalView(
            config: .init(sequences: [.navigationPreset]), leaderInstruction: "Tap Caps", leaderGesture: "Tap Caps",
            collections: [nav], configPath: path.path, defaults: fixture.defaults,
            onOpenRule: { _ in XCTFail() }, onSave: { _ in XCTFail() }, onCancel: { XCTFail() }
        )
        let host = NSHostingView(rootView: editor)
        XCTAssertLessThanOrEqual(host.fittingSize.width, SettingsWindowFit.width, "Leader Shortcuts must fit the Settings window")
        let window = EditorWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(host))
        await Task.yield()
        let focused = XCTestExpectation(description: "Search became first responder")
        window.onFocus = { focused.fulfill() }
        let find = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "f", charactersIgnoringModifiers: "f",
            isARepeat: false, keyCode: 3
        ))
        XCTAssertTrue(window.performKeyEquivalent(with: find))
        let result = await XCTWaiter.fulfillment(of: [focused], timeout: 120)
        XCTAssertEqual(result, .completed)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue((window.firstResponder as? NSTextView)?.isFieldEditor == true)
    }

    func testSequencesPackOpensTheTreeFromRulesAndFromSettingsNavigation() throws {
        let target = [SettingsNavigationUserInfo.ruleCollectionTarget: "leader-shortcuts"]
        let initial = try XCTUnwrap(SequencesEditState.requested(from: target, collections: []))
        var collection = initial.collection
        XCTAssertEqual(collection.id, PackRegistry.sequences.associatedCollectionID)
        XCTAssertEqual(collection.displayStyle, .sequences)
        collection.configuration = .sequences(.init(sequences: [.navigationPreset]))

        var presented: SequencesEditState?
        let rules = RulesTabView(sequencesEditState: Binding(get: { presented }, set: { presented = $0 }))
        let open = try XCTUnwrap(rules.detailAction(for: collection))
        open()
        XCTAssertEqual(presented?.collection.configuration.sequencesConfig, collection.configuration.sequencesConfig)
        let linked = SequencesEditState.requested(from: target, collections: [collection])
        XCTAssertEqual(linked?.collection.configuration.sequencesConfig, collection.configuration.sequencesConfig)
        XCTAssertNil(SequencesEditState.requested(from: nil, collections: [collection]))
    }

    func testGroupingAnExistingPathAndMovingTheWholeBranchIsOneUndoableEdit() throws {
        let original = SequenceDefinition(name: "Copy", keys: ["e", "c"], action: .perform(copy))
        let tree = try makeTree([original])
        XCTAssertEqual(tree.nodes[["e"]]?.isGroup, true)
        XCTAssertFalse(tree.dirty)
        tree.rename(["e"], to: "Edit")
        XCTAssertNil(tree.add(.perform(up), name: "Up", key: "u", under: ["e"]))
        XCTAssertNil(tree.add(.group, name: "Work", key: "w", under: []))
        XCTAssertNotNil(tree.problem)
        let before = tree.config
        XCTAssertNil(tree.move(["e"], under: ["w"], key: "t"))
        XCTAssertNil(tree.problem)
        XCTAssertEqual(tree.nodes[["w", "t"]]?.row.title, "Edit")
        XCTAssertEqual(tree.nodes[["w", "t", "c"]]?.definition?.id, original.id)
        XCTAssertEqual(tree.nodes[["w", "t", "u"]]?.action, up)
        XCTAssertNil(tree.nodes[["e"]])
        tree.undo()
        XCTAssertEqual(tree.config, before)
        tree.redo()
        XCTAssertNotNil(tree.nodes[["w", "t", "u"]])
        tree.remove(["w", "t"])
        XCTAssertTrue(tree.config.destinations.isEmpty)
        tree.undo()
        XCTAssertNil(tree.problem)
    }

    func testRefusedMovesLeaveTheDraftAndUndoHistoryIntact() throws {
        let tree = try makeTree([.navigationPreset, .init(name: "Copy", keys: ["a", "b", "c", "d", "e"], action: .perform(copy))])
        let before = tree.config
        XCTAssertNotNil(tree.move(["a"], under: ["a", "b"], key: "j"))
        XCTAssertNotNil(tree.move(["a"], under: [], key: "n"))
        XCTAssertNotNil(tree.move(["n"], under: ["a", "b", "c", "d", "e"], key: "f"))
        XCTAssertNotNil(tree.move(["n", "h"], under: ["n"], key: "j"))
        XCTAssertNotNil(tree.move(["n", "h"], under: [], key: "h"))
        XCTAssertNotNil(tree.add(.group, name: "Bad", key: "x", under: ["n"]))
        XCTAssertNotNil(tree.add(.perform(up), name: "Bad", key: "esc", under: []))
        XCTAssertEqual(tree.config, before)
        XCTAssertFalse(tree.canUndo)
        XCTAssertNil(tree.add(.group, name: "New", key: "m", under: []))
        XCTAssertNotNil(tree.move(["a"], under: ["m"], key: "a"))
        tree.undo()
        tree.setPause(750)
        XCTAssertFalse(tree.canRedo)
        XCTAssertEqual(tree.config.globalTimeout, 750)
    }

    func testLayerEditsApplyToOnePathAndRestoreWithoutCopyingTheLayer() throws {
        let tree = try makeTree([.navigationPreset])
        XCTAssertEqual(tree.nodes[["n", "h"]]?.owner, "Fixture")
        tree.assign(["n", "h"], to: up)
        XCTAssertEqual(tree.nodes[["n", "h"]]?.action, up)
        XCTAssertNil(tree.move(["n", "j"], under: ["n"], key: "k"))
        XCTAssertEqual(tree.nodes[["n", "k"]]?.row.title, "Move Down")
        XCTAssertNil(tree.nodes[["n", "j"]])
        XCTAssertNil(tree.add(.perform(copy), name: "Copy", key: "space", under: ["n"]))
        XCTAssertEqual(tree.config.sequences.first?.bindings, ["h": .perform(up), "j": .omit, "k": .original("j"), "spc": .perform(copy)])
        XCTAssertEqual(tree.config.sequences.count, 1)
        tree.remove(["n", "space"])
        XCTAssertNil(tree.config.sequences.first?.bindings["spc"])
        XCTAssertNil(tree.move(["n", "k"], under: ["n"], key: "j"))
        XCTAssertEqual(tree.config.sequences.first?.bindings, ["h": .perform(up)])
        tree.restoreLink(["n"])
        XCTAssertEqual(tree.config.sequences, [.navigationPreset])
        XCTAssertFalse(tree.dirty)
    }

    func testUnavailableLayerKeepsPathEditsUntilTheLayerReturns() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        let tree = try makeTree([.navigationPreset])
        tree.assign(["n", "h"], to: up)
        var disabled = nav
        disabled.isEnabled = false
        let missing = LeaderTree(config: tree.config, collections: [disabled], defaults: fixture.defaults)
        XCTAssertNotNil(missing.problem)
        XCTAssertEqual(missing.config, tree.config)
        XCTAssertFalse(missing.dirty)

        let reopened = LeaderTree(config: missing.config, collections: [nav], defaults: fixture.defaults)
        XCTAssertNil(reopened.problem)
        XCTAssertEqual(reopened.nodes[["n", "h"]]?.action, up)
        XCTAssertEqual(reopened.nodes[["n", "j"]]?.row.title, "Move Down")
    }

    func testHandwrittenSiblingsStayReadOnlyAndCannotBeShadowed() throws {
        let tree = try makeTree([.init(name: "Copy", keys: ["g", "c"], action: .perform(copy))])
        try tree.showHandwritten(HandwrittenSequences.read("(defvirtualkeys personal f4)\n(defseq personal (g p))").paths)
        XCTAssertTrue(try XCTUnwrap(tree.nodes[["g", "p"]]).handwritten)
        XCTAssertNotNil(tree.move(["g"], under: [], key: "h"))
        XCTAssertNotNil(tree.move(["g", "c"], under: ["g"], key: "p"))
        tree.remove(["g"])
        tree.remove(["g", "p"])
        XCTAssertFalse(tree.dirty)
        XCTAssertNil(tree.move(["g", "c"], under: ["g"], key: "k"))
        XCTAssertEqual(tree.nodes[["g", "p"]]?.row.title, "personal")
        XCTAssertNil(tree.problem)
        tree.showHandwritten([.init(name: "changed", keys: ["g", "k", "l"])])
        XCTAssertNotNil(tree.problem)
    }

    func testRemovingTheLastEditableChildOfAMixedBranchLeavesTheHandwrittenPath() throws {
        let tree = try makeTree([
            .init(name: "Go", keys: ["g"], action: .group),
            .init(name: "Copy", keys: ["g", "c"], action: .perform(copy))
        ])
        tree.showHandwritten([.init(name: "personal", keys: ["g", "p"])])
        tree.remove(["g", "c"])
        XCTAssertTrue(tree.config.sequences.isEmpty)
        XCTAssertEqual(tree.nodes[["g", "p"]]?.row.title, "personal")
        XCTAssertNil(tree.problem)
        tree.undo()
        XCTAssertEqual(tree.nodes[["g"]]?.row.title, "Go")
        XCTAssertFalse(tree.dirty)
    }

    func testStarterWorksWithoutAnyLayersAndCanBeUndoneInOneStep() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        let tree = LeaderTree(config: .init(), collections: [], defaults: fixture.defaults)
        XCTAssertEqual(tree.starters.map(\.keys), [["e"]])
        try tree.insertStarter(XCTUnwrap(tree.starters.first))
        XCTAssertEqual(tree.nodes[["e", "c"]]?.action, copy)
        XCTAssertEqual(tree.config.destinations.count, 3)
        XCTAssertNil(tree.problem)
        tree.undo()
        XCTAssertFalse(tree.canUndo)
        XCTAssertTrue(tree.nodes.isEmpty)
    }

    func testSharedUsesFollowMovedKeysAndExcludeReplacements() throws {
        let tree = try makeTree([.navigationPreset, .init(name: "Other", keys: ["o"], action: .activateLayer(.navigation))])
        let original = try XCTUnwrap(tree.nodes[["n", "h"]])
        XCTAssertEqual(tree.otherUses(of: original).map(\.id), [["o", "h"]])
        XCTAssertNil(tree.move(["o", "h"], under: ["o"], key: "k"))
        XCTAssertEqual(tree.otherUses(of: original).map(\.id), [["o", "k"]])
        tree.assign(["o", "k"], to: copy)
        XCTAssertTrue(tree.otherUses(of: original).isEmpty)
        XCTAssertEqual(tree.nodes[["n", "h"]]?.owner, "Fixture")
    }

    func testVimMnemonicsDoNotReplacePhysicalKeysAndVariantsFollowTheMovedKey() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        var vim = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.vimNavigation })
        vim.isEnabled = true
        fixture.defaults.set([vim.id.uuidString: VimKeyNameStyle.vim.rawValue], forKey: VimKeyNameStyle.defaultsKey)
        let tree = LeaderTree(config: .init(sequences: [.navigationPreset]), collections: [vim], defaults: fixture.defaults)
        XCTAssertEqual(tree.nodes[["n", "g"]]?.row.key, "G")
        XCTAssertEqual(tree.nodes[["n", "4"]]?.row.key, "4")
        XCTAssertNil(tree.move(["n", "g"], under: ["n"], key: "2"))
        let moved = try XCTUnwrap(tree.nodes[["n", "2"]])
        XCTAssertTrue(moved.row.detail?.contains("⇧2") == true)
        XCTAssertEqual(moved.ownerID, vim.id)
    }

    func testRestoredDraftIsStillUnsavedAndManualAliasesReserveTheirKeys() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        let tree = LeaderTree(config: .init(sequences: [.navigationPreset]), saved: .init(), collections: [nav], defaults: fixture.defaults)
        XCTAssertTrue(tree.dirty)
        tree.showHandwritten([.init(name: "mine", keys: ["min"]), .init(name: "also-mine", keys: ["eql"])])
        XCTAssertNotNil(tree.conflict("-", under: []))
        XCTAssertNotNil(tree.conflict("=", under: []))
    }

    func testSearchAndRehearsalNavigateTheDraftWithoutModifyingIt() throws {
        let tree = try makeTree()
        XCTAssertNil(tree.add(.group, name: "Work", key: "w", under: []))
        XCTAssertNil(tree.add(.group, name: "Tools", key: "t", under: ["w"]))
        XCTAssertNil(tree.add(.perform(copy), name: "Copy", key: "2", under: ["w", "t"]))
        let before = tree.config
        tree.expanded = []
        tree.search = "WT2"
        XCTAssertEqual(tree.visible.map(\.id), [["w", "t", "2"]])
        tree.search = "copy"
        XCTAssertEqual(tree.visible.map(\.id), [["w", "t", "2"]])
        tree.select(["w", "t", "2"])
        XCTAssertEqual(tree.visible.count, 3)
        var practice = LeaderRehearsal()
        practice.type("w", in: tree)
        practice.type("q", in: tree)
        XCTAssertTrue(practice.invalid)
        practice.type("t", in: tree)
        practice.step(1, in: tree)
        XCTAssertEqual(tree.page(at: practice.prefix, focused: practice.cursor).selection, 0)
        practice.back()
        XCTAssertEqual(practice.cursor, ["w", "t"])
        practice.type("t", in: tree)
        practice.type("2", in: tree)
        XCTAssertEqual(practice.completed, ["w", "t", "2"])
        practice.type("w", in: tree)
        XCTAssertEqual(practice.current, ["w"])
        XCTAssertNil(practice.completed)
        XCTAssertEqual(tree.config, before)
    }

    func testMovedPunctuationKeepsItsLabelAndPrivateLayerHasAPublicTitle() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        let reference = RuleCollection(name: "Fixture", summary: "", category: .navigation, mappings: [
            KeyMapping(input: "min", action: up, description: "Move up"),
        ], targetLayer: .navigation)
        let tree = LeaderTree(config: .init(sequences: [.navigationPreset]), collections: [reference], defaults: fixture.defaults)
        XCTAssertNil(tree.move(["n", "-"], under: ["n"], key: "="))
        let layer = try XCTUnwrap(tree.config.sequences.first?.destinationLayer)
        XCTAssertTrue(SequenceDefinition.isPathLayer(layer.capitalized))
        XCTAssertFalse(SequenceDefinition.isPathLayer("kp-path-travel"))
        XCTAssertEqual(LayerInfo.displayName(for: layer.capitalized), String(localized: "Leader Shortcuts"))
        let catalog = ShortcutCatalog(collections: [reference], editing: tree.config, defaults: fixture.defaults)
        let page = catalog.page(for: .init(id: 1, prefix: "n", nextKeys: ["eql"], remainingMs: 500, observedAt: .now,
                                           menu: .init(selected: nil, branches: [], layer: layer)))
        XCTAssertEqual(page.rows.first?.key, "=")
        XCTAssertEqual(page.rows.first?.title, "Move up")
        XCTAssertEqual(page.rows, tree.page(at: ["n"], focused: nil).rows)
    }

    func testHUDAndEditorUseTheSameLabelsAfterEditingLinkedAndStandaloneKeys() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        let tree = try makeTree([.navigationPreset])
        tree.assign(["n", "h"], to: copy)
        XCTAssertNil(tree.add(.group, name: "Work", key: "w", under: []))
        XCTAssertNil(tree.add(.perform(up), name: "Go Up", key: "u", under: ["w"]))
        let hint = ShortcutCatalog(collections: [nav], editing: tree.config, defaults: fixture.defaults)
        let layer = try XCTUnwrap(tree.config.sequences.first?.destinationLayer)
        let cases: [(String, String?, [String], [Int])] = [("", nil, ["n", "w"], [0, 1]), ("n", layer, ["h", "j"], []), ("w", nil, ["u"], [])]
        for (prefix, target, keys, branches) in cases {
            let page = hint.page(for: .init(id: 1, prefix: prefix, nextKeys: keys, remainingMs: 500, observedAt: .now,
                                            menu: .init(selected: nil, branches: branches, layer: target)))
            let preview = tree.page(at: prefix.isEmpty ? [] : [prefix], focused: nil)
            XCTAssertEqual(page.rows, preview.rows)
        }
    }
}
