import AppKit
@testable import KeyPathAppKit
import KeyPathRulesCore
import SwiftUI
import XCTest

@MainActor
final class ShortcutHUDTests: XCTestCase {
    private let now = ContinuousClock.now

    private func progress(
        prefix: String = "", keys: [String] = ["space"],
        selection: Int? = nil, branches: [Int] = [], layer: String? = nil
    ) -> KanataSequenceChange.Hint {
        .init(id: 4, prefix: prefix, nextKeys: keys, remainingMs: 500, observedAt: now,
              menu: .init(selected: selection, branches: branches, layer: layer))
    }

    private func catalog() -> ShortcutCatalog {
        let definitions = [
            SequenceDefinition(name: "Windows", keys: ["space", "w"], action: .activateLayer(.custom("window"))),
            SequenceDefinition(name: "Navigation", keys: ["space", "n"], action: .activateLayer(.navigation)),
            SequenceDefinition(name: "Punctuation", keys: [";"], action: .activateLayer(.navigation)),
        ]
        return ShortcutCatalog(collections: [
            RuleCollection(name: "Sequences", summary: "", category: .navigation, mappings: [],
                           configuration: .sequences(.init(sequences: definitions))),
            RuleCollection(name: "Move", summary: "", category: .navigation, mappings: [
                KeyMapping(input: "h", action: .keystroke(key: "left"), description: "Move left"),
                KeyMapping(input: "j", action: .keystroke(key: "down"), description: "Move down"),
            ], targetLayer: .navigation),
        ])
    }

    func testOnlyEngineKeysAreShownAndHandwrittenChoicesKeepTheirIndex() {
        let catalog = catalog()
        let page = catalog.page(for: progress(prefix: "space", keys: ["n", "p", "w"], selection: 1, branches: [0, 2]))
        XCTAssertEqual(page.rows.map(\.title), ["Navigation", "From config", "Windows"])
        XCTAssertEqual(page.rows.map(\.opensList), [true, false, true])
        XCTAssertEqual(page.selection, 1)
        let punctuation = catalog.page(for: progress(keys: ["semicolon"], branches: [0]))
        XCTAssertEqual(punctuation.rows.map(\.title), ["Punctuation"])
        XCTAssertEqual(punctuation.rows.map(\.key), [";"])
        let leaf = catalog.page(for: progress(prefix: "space n", keys: ["h"], selection: 0, layer: "nav"))
        XCTAssertEqual(leaf.rows.map(\.title), ["Move left"])
        XCTAssertEqual(leaf.rows.first?.symbol, "arrow.left")
        XCTAssertEqual(leaf.rows.first?.opensList, false)
    }

    func testNavigationSequenceRespectsVimKeyNames() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        var vim = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.vimNavigation })
        vim.isEnabled = true
        let sequences = RuleCollection(name: "Sequences", summary: "", category: .navigation, mappings: [],
                                       configuration: .sequences(.init(sequences: [.navigationPreset])))
        let destination = progress(prefix: "n", keys: ["y"], layer: "nav")
        for (style, title) in [(VimKeyNameStyle.plain, "Copy"), (.vim, "Yank")] {
            fixture.defaults.set([vim.id.uuidString: style.rawValue], forKey: VimKeyNameStyle.defaultsKey)
            let catalog = ShortcutCatalog(collections: [sequences, vim], defaults: fixture.defaults)
            XCTAssertEqual(catalog.page(for: destination).rows.map(\.title), [title])
        }
    }

    func testGoingBackRestoresTheEngineSelectionAndMovingKeepsTheSamePage() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        let vm = ContextHUDViewModel(defaults: fixture.defaults)
        let catalog = catalog()
        let parent = progress(prefix: "space", keys: ["n", "p"], selection: 0, branches: [0])
        vm.present(parent, catalog: catalog)
        let parentID = vm.page.id
        vm.present(progress(prefix: "space n", keys: ["h"], selection: 0, layer: "nav"), catalog: catalog)
        XCTAssertNotEqual(parentID, vm.page.id)
        XCTAssertFalse(vm.goingBack)
        vm.present(parent, catalog: catalog)
        XCTAssertTrue(vm.goingBack)
        XCTAssertEqual(vm.page.id, parentID)
        XCTAssertEqual(vm.page.selection, 0)
        vm.present(progress(prefix: "space", keys: ["n", "p"], selection: 1, branches: [0]), catalog: catalog)
        XCTAssertEqual(vm.page.id, parentID)
        XCTAssertEqual(vm.page.selection, 1)
    }

    func testArrowsRevealImmediatelyAndTypingCanFinishWithoutAnyWindow() {
        var timeline = SequenceHintTimeline()
        timeline.receive(.progress(progress()), delayMs: 220, now: now)
        timeline.advance(to: now + .milliseconds(219))
        XCTAssertNil(timeline.visible)
        let arrow = progress(selection: 0, branches: [0])
        timeline.receive(.progress(arrow), delayMs: 220, now: now + .milliseconds(219))
        XCTAssertEqual(timeline.visible, arrow)
        timeline.receive(.timedOut, delayMs: 220, now: now + .milliseconds(500))
        XCTAssertFalse(timeline.isActive)
        XCTAssertNil(timeline.nextUpdate)
    }

    func testManagedDestinationSuppressesOrdinaryLayerRevealEvenWhenBothEnabled() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        fixture.preferences.contextHUDDisplayMode = .both
        let controller = ContextHUDController(testMode: true, preferences: fixture.preferences)
        defer { controller.resetForTesting() }
        controller.handleSequenceChange(.progress(progress(prefix: "space n", keys: ["h"], layer: "nav")), now: now)
        controller.handleLayerChange("nav", source: .kanata)
        XCTAssertEqual(controller.sequenceHints.destination, "nav")
        XCTAssertNil(controller.layerMapTask)
        controller.handleSequenceChange(.progress(progress(prefix: "space", keys: ["n", "p"], branches: [0])), now: now)
        controller.handleLayerChange("base", source: .kanata)
        XCTAssertTrue(controller.sequenceHints.isActive)
        controller.handleSequenceChange(.completed)
        XCTAssertNil(controller.sequenceHintTask)
        XCTAssertNil(controller.window)
    }

    func testFastLayerPressCancelsDelayedLookup() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        fixture.preferences.contextHUDDisplayMode = .hudOnly
        let controller = ContextHUDController(testMode: true, preferences: fixture.preferences)
        defer { controller.resetForTesting() }
        controller.handleLayerChange("nav", source: .kanata)
        let pending = try XCTUnwrap(controller.layerMapTask)
        controller.handleKeyInput(key: "leftshift", action: "press")
        XCTAssertFalse(pending.isCancelled)
        controller.handleKeyInput(key: "j", action: "press")
        XCTAssertTrue(pending.isCancelled)
        XCTAssertNil(controller.window)
    }

    func testMenuDecoderRejectsAnOutOfRangeCursorAndOrphanedProgress() throws {
        let start = Data(#"{"SeqState":{"sequence_id":2,"prefix":"","next_keys":["space"],"phase":"Started","remaining_ms":500,"menu":{"selected":0,"branches":[0]}}}"#.utf8)
        let invalid = Data(#"{"SeqState":{"sequence_id":2,"prefix":"space","next_keys":["n"],"phase":"Advanced","remaining_ms":500,"menu":{"selected":1,"branches":[]}}}"#.utf8)
        var stream = KanataSequenceStream()
        let hint = try XCTUnwrap(stream.receive(start, at: now)?.hint)
        XCTAssertEqual(hint.menu?.branches, [0])
        XCTAssertEqual(hint.menu?.selected, 0)
        XCTAssertEqual(stream.receive(invalid, at: now), .cleared)
        XCTAssertNil(stream.receive(invalid, at: now))
    }

    func testReferenceSizeAndReadableKeycapsInBothAppearances() throws {
        let page = referencePage()
        for scheme in [ColorScheme.dark, .light] {
            let content = ShortcutHUDView(page: page)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 474)
            XCTAssertEqual(image.height, 316)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let panel = try XCTUnwrap(bitmap.colorAt(x: 38, y: 14)?.usingColorSpace(.sRGB))
            let selected = try XCTUnwrap(bitmap.colorAt(x: 44, y: 109)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(abs(selected.redComponent - panel.redComponent), 0.1)
            if scheme == .dark { XCTAssertLessThan(panel.redComponent, 0.45) }
            else { XCTAssertGreaterThan(panel.redComponent, 0.65) }
        }
    }

    func testLongListsKeepSelectionAndDetailRowsOnSmallScreens() throws {
        var row = try XCTUnwrap(referencePage().rows.first)
        row.section = "Navigation"
        row.detail = "⇧G Bottom of document"
        let rows = Array(repeating: row, count: 125)
        let screen = CGSize(width: 848, height: 540)
        for index in rows.indices {
            let layout = ShortcutLayout(rows: rows, screen: screen, focus: index)
            XCTAssertTrue(layout.columns.contains { $0.contains(index) })
            XCTAssertGreaterThanOrEqual(layout.columnWidth, 225)
            XCTAssertLessThanOrEqual(CGFloat(layout.columns.count) * (layout.columnWidth + 8), screen.width)
            XCTAssertTrue(layout.columns.allSatisfy { CGFloat($0.count) * 64 <= screen.height - 144 })
        }
    }

    func testShortPracticePreviewPagesThroughOneChoiceAtATime() {
        let rows = referencePage().rows
        for index in rows.indices {
            let layout = ShortcutLayout(rows: rows, screen: CGSize(width: 420, height: 96), isPreview: true, focus: index)
            XCTAssertEqual(layout.columns, [index ..< (index + 1)])
            XCTAssertEqual(layout.sheetCount, rows.count)
        }
    }

    func testHostingViewResizesWithTheCurrentPage() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        let vm = ContextHUDViewModel(defaults: fixture.defaults)
        let catalog = catalog()
        vm.present(progress(), catalog: catalog)
        let host = NSHostingView(rootView: ContextHUDView(viewModel: vm))
        host.sizingOptions = [.intrinsicContentSize]
        for keys in [["space"], ["n", "p", "w"], ["n", "w"], ["p"]] {
            vm.present(progress(prefix: keys.first == "space" ? "" : "space", keys: keys), catalog: catalog)
            host.invalidateIntrinsicContentSize()
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.height, 18 + CGFloat(keys.count) * 35)
        }
    }

    private func referencePage() -> ShortcutPage {
        var page = ShortcutPage()
        page.rows = [("N", "Navigation", "nav"), ("W", "Windows", "window"), ("M", "Media", "media"), ("S", "Symbols", "sym")].map {
            let category = ShortcutPage.category($0.2)
            return .init(key: $0.0, title: $0.1, symbol: category.symbol, color: category.color, opensList: true)
        }
        page.selection = 1
        return page
    }
}
