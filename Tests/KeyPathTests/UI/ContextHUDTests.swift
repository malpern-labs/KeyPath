@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

// MARK: - HUDContentResolver Tests

final class HUDContentResolverTests: XCTestCase {
    /// Layer name matching
    func testWindowLayerName() {
        let style = HUDContentResolver.resolve(layerName: "window", keyMap: [:], collections: [])
        XCTAssertEqual(style, .windowSnappingGrid)
    }

    func testSnapLayerName() {
        let style = HUDContentResolver.resolve(layerName: "snap", keyMap: [:], collections: [])
        XCTAssertEqual(style, .windowSnappingGrid)
    }

    func testWindowSnapCompoundName() {
        let style = HUDContentResolver.resolve(layerName: "window-snap", keyMap: [:], collections: [])
        XCTAssertEqual(style, .windowSnappingGrid)
    }

    func testLauncherLayerName() {
        let style = HUDContentResolver.resolve(layerName: "launcher", keyMap: [:], collections: [])
        XCTAssertEqual(style, .launcherIcons)
    }

    func testSymbolLayerName() {
        let style = HUDContentResolver.resolve(layerName: "sym", keyMap: [:], collections: [])
        XCTAssertEqual(style, .symbolPicker)
    }

    func testSymbolsLayerName() {
        let style = HUDContentResolver.resolve(layerName: "symbols", keyMap: [:], collections: [])
        XCTAssertEqual(style, .symbolPicker)
    }

    func testSymbolSingularLayerName() {
        let style = HUDContentResolver.resolve(layerName: "symbol", keyMap: [:], collections: [])
        XCTAssertEqual(style, .symbolPicker)
    }

    func testDefaultForUnknownLayer() {
        let style = HUDContentResolver.resolve(layerName: "nav", keyMap: [:], collections: [])
        XCTAssertEqual(style, .shortcuts)
    }

    func testLayerNameCaseInsensitive() {
        let style = HUDContentResolver.resolve(layerName: "Window", keyMap: [:], collections: [])
        XCTAssertEqual(style, .windowSnappingGrid)
    }

    func testEmptyKeyMapDefaultsList() {
        let style = HUDContentResolver.resolve(layerName: "custom", keyMap: [:], collections: [])
        XCTAssertEqual(style, .shortcuts)
    }

    /// Collection-based resolution
    func testWindowSnappingCollectionOverridesDefault() {
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.windowSnapping),
        ]
        let style = HUDContentResolver.resolve(layerName: "custom", keyMap: keyMap, collections: [])
        XCTAssertEqual(style, .windowSnappingGrid)
    }

    func testLauncherCollectionOverridesDefault() {
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .mapped(displayLabel: "Safari", outputKey: "s", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.launcher),
        ]
        let style = HUDContentResolver.resolve(layerName: "custom", keyMap: keyMap, collections: [])
        XCTAssertEqual(style, .launcherIcons)
    }

    func testSymbolCollectionOverridesDefault() {
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .mapped(displayLabel: "!", outputKey: "excl", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.symbolLayer),
        ]
        let style = HUDContentResolver.resolve(layerName: "custom", keyMap: keyMap, collections: [])
        XCTAssertEqual(style, .symbolPicker)
    }

    func testAppLaunchIdentifierTriggersLauncherStyle() {
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .appLaunch(appIdentifier: "com.apple.Safari"),
        ]
        let style = HUDContentResolver.resolve(layerName: "custom", keyMap: keyMap, collections: [])
        XCTAssertEqual(style, .launcherIcons)
    }

    func testTransparentKeysIgnoredForCollectionCounting() {
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .transparent(fallbackLabel: "A", collectionId: RuleCollectionIdentifier.windowSnapping),
        ]
        let style = HUDContentResolver.resolve(layerName: "custom", keyMap: keyMap, collections: [])
        XCTAssertEqual(style, .shortcuts, "Transparent keys should not trigger collection-based resolution")
    }

    // Priority: layer name wins over collection
    func testLayerNameTakesPriorityOverCollectionId() {
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vimNavigation),
        ]
        // Layer name says "window" -> windowSnappingGrid even though collection is vim
        let style = HUDContentResolver.resolve(layerName: "window", keyMap: keyMap, collections: [])
        XCTAssertEqual(style, .windowSnappingGrid)
    }
}

// MARK: - ContextHUDViewModel Tests

@MainActor
final class ContextHUDViewModelTests: XCTestCase {
    func testUpdatePopulatesGroups() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            4: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "←"), // h
            38: .mapped(displayLabel: "Down", outputKey: "down", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "↓"), // j
        ]

        let collection = RuleCollection(
            id: RuleCollectionIdentifier.vimNavigation,
            name: "Vim Navigation",
            summary: "Vim keys",
            category: .navigation,
            mappings: [],
            targetLayer: .navigation
        )

        vm.update(layerName: "nav", keyMap: keyMap, collections: [collection], style: .shortcuts)

        XCTAssertEqual(vm.layerName, "nav")
        XCTAssertEqual(vm.style, .shortcuts)
        // Vim entries are split into sub-groups; h and j are both Move
        XCTAssertEqual(vm.groups.count, 1)
        XCTAssertEqual(vm.groups.first?.name, "Move")
        XCTAssertEqual(vm.groups.first?.entries.count, 2)
    }

    func testFiltersTransparentKeys() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil),
            1: .transparent(fallbackLabel: "A"),
        ]

        vm.update(layerName: "nav", keyMap: keyMap, collections: [], style: .shortcuts)

        XCTAssertEqual(vm.allEntries.count, 1)
        XCTAssertEqual(vm.allEntries.first?.action, "Left")
    }

    func testFiltersLayerSwitchKeysIncluded() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .layerSwitch(displayLabel: "NAV"),
        ]

        vm.update(layerName: "base", keyMap: keyMap, collections: [], style: .shortcuts)

        XCTAssertEqual(vm.allEntries.count, 1, "Layer switch keys should be included")
        XCTAssertEqual(vm.allEntries.first?.action, "NAV")
    }

    func testClear() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil),
        ]

        vm.update(layerName: "nav", keyMap: keyMap, collections: [], style: .shortcuts)
        XCTAssertFalse(vm.allEntries.isEmpty)

        vm.clear()
        XCTAssertTrue(vm.allEntries.isEmpty)
        XCTAssertTrue(vm.groups.isEmpty)
        XCTAssertEqual(vm.layerName, "")
        XCTAssertEqual(vm.style, .shortcuts)
    }

    func testMultipleCollectionGroups() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "←"),
            1: .mapped(displayLabel: "Snap", outputKey: "s", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.windowSnapping),
        ]

        let collections = [
            RuleCollection(
                id: RuleCollectionIdentifier.vimNavigation,
                name: "Vim Navigation",
                summary: "", category: .navigation, mappings: [],
                targetLayer: .navigation
            ),
            RuleCollection(
                id: RuleCollectionIdentifier.windowSnapping,
                name: "Window Snapping",
                summary: "", category: .navigation, mappings: [],
                targetLayer: .custom("window")
            ),
        ]

        vm.update(layerName: "custom", keyMap: keyMap, collections: collections, style: .shortcuts)

        XCTAssertEqual(vm.groups.count, 2)
        let names = vm.groups.map(\.name).sorted()
        XCTAssertEqual(names, ["Move", "Window Snapping"])
    }

    func testEntriesSortedByKeyCode() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            10: .mapped(displayLabel: "J", outputKey: "j", outputKeyCode: nil),
            5: .mapped(displayLabel: "H", outputKey: "h", outputKeyCode: nil),
            15: .mapped(displayLabel: "L", outputKey: "l", outputKeyCode: nil),
        ]

        vm.update(layerName: "nav", keyMap: keyMap, collections: [], style: .shortcuts)

        XCTAssertEqual(vm.allEntries.map(\.keyCode), [5, 10, 15])
    }

    func testEmptyKeyMap() {
        let vm = ContextHUDViewModel()
        vm.update(layerName: "nav", keyMap: [:], collections: [], style: .shortcuts)

        XCTAssertEqual(vm.layerName, "nav")
        XCTAssertTrue(vm.allEntries.isEmpty)
        XCTAssertTrue(vm.groups.isEmpty)
    }

    func testAllTransparentKeysResultsInEmptyEntries() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .transparent(fallbackLabel: "A"),
            1: .transparent(fallbackLabel: "B"),
        ]

        vm.update(layerName: "nav", keyMap: keyMap, collections: [], style: .shortcuts)

        XCTAssertTrue(vm.allEntries.isEmpty)
    }

    func testAppLaunchEntryPreservesIdentifier() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .appLaunch(appIdentifier: "com.apple.Safari"),
        ]

        vm.update(layerName: "launcher", keyMap: keyMap, collections: [], style: .launcherIcons)

        XCTAssertEqual(vm.allEntries.count, 1)
        XCTAssertEqual(vm.allEntries.first?.appIdentifier, "com.apple.Safari")
    }

    func testUrlEntryPreservesIdentifier() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .webURL(url: "https://github.com"),
        ]

        vm.update(layerName: "nav", keyMap: keyMap, collections: [], style: .shortcuts)

        XCTAssertEqual(vm.allEntries.count, 1)
        XCTAssertEqual(vm.allEntries.first?.urlIdentifier, "https://github.com")
    }

    func testStyleIsPassedThrough() {
        let vm = ContextHUDViewModel()
        vm.update(layerName: "snap", keyMap: [:], collections: [], style: .windowSnappingGrid)
        XCTAssertEqual(vm.style, .windowSnappingGrid)

        vm.update(layerName: "launcher", keyMap: [:], collections: [], style: .launcherIcons)
        XCTAssertEqual(vm.style, .launcherIcons)
    }

    func testKeysWithNoCollectionGroupedAsDefault() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil),
            1: .mapped(displayLabel: "Right", outputKey: "right", outputKeyCode: nil),
        ]

        vm.update(layerName: "nav", keyMap: keyMap, collections: [], style: .shortcuts)

        XCTAssertEqual(vm.groups.count, 1)
        XCTAssertEqual(vm.groups.first?.name, "Keys")
        XCTAssertEqual(vm.groups.first?.entries.count, 2)
    }

    // MARK: - Vim Sub-Group Tests

    func testVimEntriesSplitIntoSubGroups() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            // Movement
            4: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "←"),
            38: .mapped(displayLabel: "Down", outputKey: "down", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "↓"),
            // Editing
            0: .mapped(displayLabel: "Append", outputKey: "a", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "a"),
            16: .mapped(displayLabel: "Yank", outputKey: "y", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "yank"),
            // Search
            44: .mapped(displayLabel: "Find", outputKey: "slash", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "find"),
        ]

        let collection = RuleCollection(
            id: RuleCollectionIdentifier.vimNavigation,
            name: "Vim Navigation",
            summary: "", category: .navigation, mappings: [],
            targetLayer: .navigation
        )

        vm.update(layerName: "nav", keyMap: keyMap, collections: [collection], style: .shortcuts)

        // Same groups, order and names as Settings (VimLayerReference / VimCategory).
        let names = vm.groups.map(\.name)
        XCTAssertEqual(names, ["Move", "Search", "Clipboard"],
                       "Sub-groups follow Settings: Move → Edit → Search → Clipboard")
        XCTAssertEqual(vm.groups[0].entries.map(\.keycap), ["h", "j", "a"], "Move lists h j k l before Append")
        XCTAssertEqual(vm.groups[0].entries.map(\.action), ["Left", "Down", "Append"])
        XCTAssertEqual(vm.groups[1].entries.map(\.action), ["Find"])
        XCTAssertEqual(vm.groups[2].entries.map(\.action), ["Copy"], "y reads Copy, not Yank")
    }

    func testVimSubGroupsPreserveColor() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            4: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "←"),
            0: .mapped(displayLabel: "Append", outputKey: "a", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "a"),
        ]

        let collection = RuleCollection(
            id: RuleCollectionIdentifier.vimNavigation,
            name: "Vim Navigation",
            summary: "", category: .navigation, mappings: [],
            targetLayer: .navigation
        )

        vm.update(layerName: "nav", keyMap: keyMap, collections: [collection], style: .shortcuts)

        // All vim sub-groups should have the same color
        let colors = Set(vm.groups.map(\.color.description))
        XCTAssertEqual(colors.count, 1, "All vim sub-groups should share the same color")
    }

    func testVimEntriesWithoutVimLabelGoToOther() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            4: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vimNavigation, vimLabel: "←"),
            // This entry has no vimLabel → "Other"
            99: .mapped(displayLabel: "Custom", outputKey: "x", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vimNavigation),
        ]

        let collection = RuleCollection(
            id: RuleCollectionIdentifier.vimNavigation,
            name: "Vim Navigation",
            summary: "", category: .navigation, mappings: [],
            targetLayer: .navigation
        )

        vm.update(layerName: "nav", keyMap: keyMap, collections: [collection], style: .shortcuts)

        let names = vm.groups.map(\.name)
        XCTAssertTrue(names.contains("Move"))
        XCTAssertTrue(names.contains("Other"))
    }

    // MARK: - Vallack Sub-Group Tests

    func testVallackEntriesSplitByHand() {
        let vm = ContextHUDViewModel()
        // Left hand: q(12), w(13) — Right hand: h(4), j(38), ;(41)
        let keyMap: [UInt16: LayerKeyInfo] = [
            12: .mapped(displayLabel: "Tab", outputKey: "tab", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vallackNavigation),
            13: .mapped(displayLabel: "Esc", outputKey: "esc", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vallackNavigation),
            4: .mapped(displayLabel: "←", outputKey: "left", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vallackNavigation),
            38: .mapped(displayLabel: "↓", outputKey: "down", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vallackNavigation),
            41: .mapped(displayLabel: "⌘V", outputKey: "M-v", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vallackNavigation),
        ]

        let collection = RuleCollection(
            id: RuleCollectionIdentifier.vallackNavigation,
            name: "Ben Vallack Approach",
            summary: "", category: .navigation,
            mappings: [
                KeyMapping(input: "q", action: .keystroke(key: "tab"), description: "tab", sectionLabel: "✋ Left hand"),
                KeyMapping(input: "w", action: .keystroke(key: "esc"), description: "esc"),
                KeyMapping(input: "h", action: .keystroke(key: "left"), description: "←", sectionBreak: true, sectionLabel: "🤚 Right hand"),
                KeyMapping(input: "j", action: .keystroke(key: "down"), description: "↓"),
                KeyMapping(input: ";", action: .keystroke(key: "M-v"), description: "⌘V"),
            ],
            targetLayer: .custom("vallack-nav")
        )

        vm.update(layerName: "vallack-nav", keyMap: keyMap, collections: [collection], style: .shortcuts)

        XCTAssertEqual(vm.groups.count, 2, "Should split into Left hand and Right hand")
        XCTAssertEqual(vm.groups[0].name, "✋ Left hand")
        XCTAssertEqual(vm.groups[1].name, "🤚 Right hand")
        XCTAssertEqual(vm.groups[0].entries.count, 2)
        XCTAssertEqual(vm.groups[1].entries.count, 3)
    }

    func testVallackUsesDescriptionLabels() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            12: .mapped(displayLabel: "Tab", outputKey: "tab", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vallackNavigation),
            4: .mapped(displayLabel: "←", outputKey: "left", outputKeyCode: nil,
                       collectionId: RuleCollectionIdentifier.vallackNavigation),
        ]

        let collection = RuleCollection(
            id: RuleCollectionIdentifier.vallackNavigation,
            name: "Ben Vallack Approach",
            summary: "", category: .navigation,
            mappings: [
                KeyMapping(input: "q", action: .keystroke(key: "tab"), description: "tab", sectionLabel: "✋ Left hand"),
                KeyMapping(input: "h", action: .keystroke(key: "left"), description: "←", sectionBreak: true, sectionLabel: "🤚 Right hand"),
            ],
            targetLayer: .custom("vallack-nav")
        )

        vm.update(layerName: "vallack-nav", keyMap: keyMap, collections: [collection], style: .shortcuts)

        let leftEntry = vm.groups[0].entries.first
        XCTAssertEqual(leftEntry?.action, "tab", "Should use KeyMapping.description, not displayLabel")
        let rightEntry = vm.groups[1].entries.first
        XCTAssertEqual(rightEntry?.action, "←")
    }

    func testVallackSemicolonMatchesPunctuationInput() {
        let vm = ContextHUDViewModel()
        // keyCode 41 → kanata "semicolon", but collection uses ";" as input
        let keyMap: [UInt16: LayerKeyInfo] = [
            41: .mapped(displayLabel: "⌘V", outputKey: "M-v", outputKeyCode: nil,
                        collectionId: RuleCollectionIdentifier.vallackNavigation),
        ]

        let collection = RuleCollection(
            id: RuleCollectionIdentifier.vallackNavigation,
            name: "Ben Vallack Approach",
            summary: "", category: .navigation,
            mappings: [
                KeyMapping(input: ";", action: .keystroke(key: "M-v"), description: "⌘V", sectionLabel: "🤚 Right hand"),
            ],
            targetLayer: .custom("vallack-nav")
        )

        vm.update(layerName: "vallack-nav", keyMap: keyMap, collections: [collection], style: .shortcuts)

        XCTAssertEqual(vm.groups.count, 1)
        XCTAssertEqual(vm.groups.first?.entries.first?.action, "⌘V",
                       "Semicolon key should match ';' input via punctuation alias")
    }

    // MARK: - Hold Label Tests

    func testUpdateWithHoldLabels() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            57: .mapped(displayLabel: "Esc", outputKey: "esc", outputKeyCode: nil),
            4: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil),
        ]
        let holdLabels: [UInt16: String] = [57: "✦"]

        vm.update(layerName: "nav", keyMap: keyMap, collections: [], style: .shortcuts, holdLabels: holdLabels)

        let capsEntry = vm.allEntries.first { $0.keyCode == 57 }
        XCTAssertEqual(capsEntry?.holdAction, "Hyper", "A list has room for the word")
        XCTAssertEqual(capsEntry?.keycap, "Caps Lock")

        let otherEntry = vm.allEntries.first { $0.keyCode == 4 }
        XCTAssertNil(otherEntry?.holdAction)
    }

    func testHoldLabelSameAsTapFiltered() {
        let vm = ContextHUDViewModel()
        let keyMap: [UInt16: LayerKeyInfo] = [
            0: .mapped(displayLabel: "Left", outputKey: "left", outputKeyCode: nil),
        ]
        // Hold label matches tap label — should be filtered out
        let holdLabels: [UInt16: String] = [0: "Left"]

        vm.update(layerName: "nav", keyMap: keyMap, collections: [], style: .shortcuts, holdLabels: holdLabels)

        XCTAssertNil(vm.allEntries.first?.holdAction, "Hold label same as tap should be filtered")
    }

    func testClearResetsPressedAndHoldState() {
        let vm = ContextHUDViewModel()
        vm.pressedKeyCodes = [1, 2, 3]
        vm.activeHoldLabels = [1: "✦"]

        vm.clear()

        XCTAssertTrue(vm.pressedKeyCodes.isEmpty)
        XCTAssertTrue(vm.activeHoldLabels.isEmpty)
    }

    func testPressedKeyCodes() {
        let vm = ContextHUDViewModel()
        vm.pressedKeyCodes.insert(4)
        XCTAssertTrue(vm.pressedKeyCodes.contains(4))

        vm.pressedKeyCodes.remove(4)
        XCTAssertFalse(vm.pressedKeyCodes.contains(4))
    }

    func testHoldBadgesComputed() {
        let vm = ContextHUDViewModel()
        vm.activeHoldLabels = [57: "✦", 58: "⌘"]
        XCTAssertEqual(vm.holdBadges, ["⌘", "✦"])
    }

    func testHoldBadgesDeduplicates() {
        let vm = ContextHUDViewModel()
        vm.activeHoldLabels = [57: "✦", 58: "✦"]
        XCTAssertEqual(vm.holdBadges, ["✦"])
    }
}

// MARK: - ContextHUDController Tests

@MainActor
struct ContextHUDPreferenceFixture {
    let suite = "KeyPathTests.ContextHUD.\(UUID().uuidString)"
    let defaults: UserDefaults
    let preferences: PreferencesService

    init() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        self.defaults = defaults
        preferences = PreferencesService(leaderDefaults: defaults, defaults: defaults, notificationCenter: NotificationCenter())
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
    }
}

@MainActor
final class ContextHUDControllerTests: XCTestCase {
    private var controller: ContextHUDController!
    private var preferenceFixture: ContextHUDPreferenceFixture!

    override func setUp() async throws {
        try await super.setUp()
        preferenceFixture = try ContextHUDPreferenceFixture()
        controller = ContextHUDController(testMode: true, preferences: preferenceFixture.preferences)
    }

    override func tearDown() async throws {
        controller?.resetForTesting()
        controller = nil
        preferenceFixture?.remove()
        preferenceFixture = nil
        try await super.tearDown()
    }

    func testSequenceHintsAreIndependentOfLayerDisplayAndHonorAppExclusions() {
        let hint = KanataSequenceChange.Hint(id: 1, prefix: "", nextKeys: ["space"], remainingMs: 500, observedAt: .now)
        let change = KanataSequenceChange.progress(hint)
        let preferences = preferenceFixture.preferences
        let app = "test.\(UUID().uuidString)"
        controller.frontmostBundleID = { app }
        preferences.showSequenceHints = false
        for mode in ContextHUDDisplayMode.allCases {
            preferences.contextHUDDisplayMode = mode
            controller.handleSequenceChange(change, now: hint.observedAt)
            XCTAssertNil(controller.sequenceHintTask)
        }
        preferences.showSequenceHints = true
        preferences.contextHUDDisplayMode = .none
        preferences.overlaySuppressedBundleIDs = [app]
        controller.handleSequenceChange(change, now: hint.observedAt)
        XCTAssertNil(controller.sequenceHintTask)
        preferences.overlaySuppressedBundleIDs = []
        controller.handleSequenceChange(change, now: hint.observedAt)
        let pending = controller.sequenceHintTask
        XCTAssertNotNil(pending)
        XCTAssertNil(controller.testViewModel.sequenceHint)
        controller.suppressForApp()
        XCTAssertEqual(pending?.isCancelled, true)
        XCTAssertNil(controller.sequenceHintTask)
    }

    func testSequenceTakesPriorityOverCheatSheetAndDelayedLayer() throws {
        let hint = KanataSequenceChange.Hint(id: 1, prefix: "", nextKeys: ["space"], remainingMs: 500, observedAt: .now)
        let preferences = preferenceFixture.preferences
        preferences.contextHUDDisplayMode = .hudOnly
        controller.handleLayerChange("nav", source: .push)
        let pending = try XCTUnwrap(controller.layerMapTask)
        controller.cheatSheetVisible = true
        controller.handleSequenceChange(.progress(hint), now: hint.observedAt)
        XCTAssertTrue(pending.isCancelled)
        XCTAssertFalse(controller.cheatSheetVisible)
        XCTAssertEqual(controller.currentPreviousLayer, "base")
        let reveal = try XCTUnwrap(controller.sequenceHintTask)
        controller.handleLayerChange("nav", source: .kanata)
        controller.showKindaVimCheatSheet()
        preferences.contextHUDDisplayMode = .none
        controller.stopLayerHints()
        XCTAssertFalse(reveal.isCancelled)
        XCTAssertTrue(controller.sequenceHints.isActive)
        XCTAssertFalse(controller.cheatSheetVisible)
        XCTAssertNil(controller.layerMapTask)
        controller.handleSequenceChange(.completed)
        XCTAssertTrue(reveal.isCancelled)
        XCTAssertNil(controller.window)
    }

    func testChangingRulesCancelsStaleLayerLabelsAndPreservesSequence() throws {
        preferenceFixture.preferences.contextHUDDisplayMode = .hudOnly
        controller.handleLayerChange("nav", source: .kanata)
        let pending = try XCTUnwrap(controller.layerMapTask)
        controller.invalidateShortcutCatalog()
        XCTAssertTrue(pending.isCancelled)
        XCTAssertNil(controller.layerMapTask)
        let hint = KanataSequenceChange.Hint(id: 1, prefix: "", nextKeys: ["space"], remainingMs: 500, observedAt: .now)
        controller.handleSequenceChange(.progress(hint), now: hint.observedAt)
        controller.invalidateShortcutCatalog()
        XCTAssertTrue(controller.sequenceHints.isActive)
        controller.handleSequenceChange(.cleared)
        XCTAssertNil(controller.window)
    }

    func testSequenceCompletionDoesNotCancelPendingLayerOrCheatSheet() {
        let mapping = Task<Void, Never> {}
        controller.layerMapTask = mapping
        controller.cheatSheetVisible = true
        let generation = controller.presentationGeneration
        controller.handleSequenceChange(.completed)
        XCTAssertFalse(mapping.isCancelled)
        XCTAssertTrue(controller.cheatSheetVisible)
        XCTAssertEqual(controller.presentationGeneration, generation)
    }

    func testConsumingLayerInSameBurstCancelsItsDeferredPresentation() {
        preferenceFixture.preferences.contextHUDDisplayMode = .hudOnly
        let hint = KanataSequenceChange.Hint(id: 1, prefix: "space", nextKeys: ["n"], remainingMs: 500, observedAt: .now)
        controller.handleSequenceChange(.progress(hint), now: hint.observedAt)
        controller.handleSequenceChange(.completed)
        XCTAssertFalse(controller.sequenceHints.isActive)
        controller.showForLayer("nav")
        let pending = controller.layerMapTask
        controller.dismiss()
        XCTAssertEqual(pending?.isCancelled, true)
        XCTAssertNil(controller.window)
    }

    func testSequenceKeyLabels() {
        XCTAssertEqual(ShortcutCatalog.label("space"), "Space")
        XCTAssertEqual(ShortcutCatalog.label("S-C-a"), "⇧⌃A")
        XCTAssertEqual(ShortcutCatalog.label("M-p"), "⌘P")
        XCTAssertEqual(ShortcutCatalog.label("f17"), "F17")
    }

    func testExcludingActiveAppInvalidatesPendingHUDAndDismissesCheatSheet() {
        let app = "test.\(UUID().uuidString)"
        controller.frontmostBundleID = { app }
        let preferences = preferenceFixture.preferences
        XCTAssertFalse(controller.isSuppressedForApp)
        let pending = Task<Void, Never> {}
        controller.layerMapTask = pending
        controller.cheatSheetVisible = true
        let generation = controller.presentationGeneration

        preferences.overlaySuppressedBundleIDs.insert(app)
        controller.showForLayer("nav")

        XCTAssertTrue(pending.isCancelled)
        XCTAssertNil(controller.layerMapTask)
        XCTAssertNotEqual(controller.presentationGeneration, generation)
        XCTAssertFalse(controller.cheatSheetVisible)
        controller.showKindaVimCheatSheet()
        XCTAssertFalse(controller.cheatSheetVisible)
        XCTAssertNil(controller.window)
    }

    func testExclusionsPersistAndFollowFrontmostApp() {
        let app = "test.\(UUID().uuidString)"
        let preferences = preferenceFixture.preferences
        let defaults = preferenceFixture.defaults
        func reloaded() -> PreferencesService {
            PreferencesService(leaderDefaults: defaults, defaults: defaults, notificationCenter: NotificationCenter())
        }

        preferences.overlaySuppressedBundleIDs.insert(app)
        XCTAssertTrue(reloaded().overlaySuppressedBundleIDs.contains(app))
        controller.frontmostBundleID = { app }
        XCTAssertTrue(controller.isSuppressedForApp)
        controller.frontmostBundleID = { nil }
        XCTAssertFalse(controller.isSuppressedForApp)

        preferences.overlaySuppressedBundleIDs.remove(app)
        controller.frontmostBundleID = { app }
        XCTAssertFalse(controller.isSuppressedForApp)
        XCTAssertFalse(reloaded().overlaySuppressedBundleIDs.contains(app))
    }

    // MARK: - Display Mode Gating

    func testOverlayOnlyModeBlocksHUD() {
        preferenceFixture.preferences.contextHUDDisplayMode = .overlayOnly

        controller.handleLayerChange("nav", source: nil)

        // Should NOT have changed previous layer (early return before that logic)
        XCTAssertEqual(controller.currentPreviousLayer, "base")
    }

    func testHudOnlyModeAllowsHUD() {
        preferenceFixture.preferences.contextHUDDisplayMode = .hudOnly

        controller.handleLayerChange("nav", source: nil)

        XCTAssertEqual(controller.currentPreviousLayer, "nav")
    }

    func testBothModeAllowsHUD() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both

        controller.handleLayerChange("nav", source: nil)

        XCTAssertEqual(controller.currentPreviousLayer, "nav")
    }

    // MARK: - Layer Change Logic

    func testSameLayerSkipped() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both

        controller.handleLayerChange("nav", source: nil)
        XCTAssertEqual(controller.currentPreviousLayer, "nav")

        // Same layer again - should be a no-op
        controller.handleLayerChange("nav", source: nil)
        XCTAssertEqual(controller.currentPreviousLayer, "nav")
    }

    func testBaseLayerDismissesInHoldMode() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both
        preferenceFixture.preferences.contextHUDTriggerMode = .holdToShow

        // Go to nav first
        controller.handleLayerChange("nav", source: nil)
        XCTAssertEqual(controller.currentPreviousLayer, "nav")

        // Return to base - should update previousLayer (dismiss path)
        controller.handleLayerChange("base", source: nil)
        XCTAssertEqual(controller.currentPreviousLayer, "base")
    }

    func testBaseLayerKeepsHUDInTapMode() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both
        preferenceFixture.preferences.contextHUDTriggerMode = .tapToToggle

        // Go to nav first
        controller.handleLayerChange("nav", source: nil)
        XCTAssertEqual(controller.currentPreviousLayer, "nav")

        // Return to base - tap mode still updates previousLayer but doesn't call dismiss
        controller.handleLayerChange("base", source: nil)
        XCTAssertEqual(controller.currentPreviousLayer, "base")
    }

    func testLayerNameWhitespaceNormalized() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both

        controller.handleLayerChange("  nav  ", source: nil)
        XCTAssertEqual(controller.currentPreviousLayer, "  nav  ")
    }

    func testLayerNameCaseInsensitiveComparison() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both

        controller.handleLayerChange("Nav", source: nil)
        XCTAssertEqual(controller.currentPreviousLayer, "Nav")

        // "nav" should be treated as same layer (case insensitive)
        controller.handleLayerChange("nav", source: nil)
        XCTAssertEqual(controller.currentPreviousLayer, "Nav", "Should skip - same layer case-insensitive")
    }

    // MARK: - One-Shot Override

    func testUnknownLeaderModeNeverSuppressesAnEngineLayerChange() {
        preferenceFixture.preferences.contextHUDDisplayMode = .hudOnly
        preferenceFixture.preferences.contextHUDTriggerMode = .tapToToggle
        controller.cachedEnabledCollections = []
        controller.handleLayerChange("nav", source: .push)
        controller.handleLayerChange("window", source: .kanata)
        XCTAssertEqual(controller.currentPreviousLayer, "nav")
        controller.invalidateShortcutCatalog()
        controller.handleLayerChange("nav", source: .push)
        controller.handleLayerChange("window", source: .kanata)
        XCTAssertEqual(controller.currentPreviousLayer, "window")
    }

    func testPushSourceActivatesOneShot() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both

        controller.handleLayerChange("nav", source: .push)
        XCTAssertEqual(controller.currentPreviousLayer, "nav")
    }

    func testPushBaseClearsOneShot() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both

        controller.handleLayerChange("nav", source: .push)
        controller.handleLayerChange("base", source: .push)
        XCTAssertEqual(controller.currentPreviousLayer, "base")
    }

    func testKanataBaseClearsOneShotOverride() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both
        preferenceFixture.preferences.contextHUDTriggerMode = .tapToToggle

        // Activate one-shot for "nav"
        controller.handleLayerChange("nav", source: .push)

        // Kanata reports "base" while one-shot is active - should be honored
        controller.handleLayerChange("base", source: .kanata)
        XCTAssertEqual(controller.currentPreviousLayer, "base", "Kanata base should always clear one-shot override")
    }

    // MARK: - Hold Activated

    func testHoldActivatedAddsLabel() {
        // "caps" → keyCode 57 in kanataNameToKeyCode
        controller.handleHoldActivated(key: "caps", action: "lctl+lmet+lalt+lsft")
        XCTAssertEqual(controller.testViewModel.activeHoldLabels[57], "✦")
    }

    func testKeyReleaseRemovesHoldLabel() {
        controller.handleHoldActivated(key: "caps", action: "lctl+lmet+lalt+lsft")
        XCTAssertNotNil(controller.testViewModel.activeHoldLabels[57])

        controller.handleKeyInput(key: "caps", action: "release")
        XCTAssertNil(controller.testViewModel.activeHoldLabels[57])
    }

    func testKeyPressAddsToPressed() {
        controller.handleKeyInput(key: "h", action: "press")
        XCTAssertTrue(controller.testViewModel.pressedKeyCodes.contains(4))
    }

    func testKeyReleaseRemovesFromPressed() {
        controller.handleKeyInput(key: "h", action: "press")
        XCTAssertTrue(controller.testViewModel.pressedKeyCodes.contains(4))

        controller.handleKeyInput(key: "h", action: "release")
        XCTAssertFalse(controller.testViewModel.pressedKeyCodes.contains(4))
    }

    // MARK: - Key Input Handling

    func testEscCancelsPendingHUDLayerMapping() {
        let pendingMapping = Task<Void, Never> { await Task.yield() }
        controller.layerMapTask = pendingMapping

        controller.handleKeyInput(key: "esc", action: "press")

        XCTAssertTrue(pendingMapping.isCancelled)
    }

    func testEscapeDismisses() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both

        // Kanata may report escape as "escape" instead of "esc"
        controller.handleKeyInput(key: "escape", action: "press")
        // No crash = passes
    }

    func testReleaseActionIgnored() {
        preferenceFixture.preferences.contextHUDDisplayMode = .both

        // Release events should be ignored
        controller.handleKeyInput(key: "esc", action: "release")
        // No crash = passes
    }

    func testNilKeyIgnored() {
        controller.handleKeyInput(key: nil, action: "press")
        // No crash = passes
    }

    func testModifierKeyDoesNotDismissInHoldMode() {
        preferenceFixture.preferences.contextHUDTriggerMode = .holdToShow

        // Modifier keys should not dismiss
        controller.handleKeyInput(key: "leftshift", action: "press")
        controller.handleKeyInput(key: "leftmeta", action: "press")
        controller.handleKeyInput(key: "capslock", action: "press")
        // No crash = passes (modifier keys are filtered out)
    }
}

// MARK: - Preferences Persistence Tests

@MainActor
final class ContextHUDPreferencesTests: XCTestCase {
    func testDisplayModePersistence() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        fixture.preferences.contextHUDDisplayMode = .hudOnly
        XCTAssertEqual(fixture.defaults.string(forKey: "KeyPath.ContextHUD.DisplayMode"), "hudOnly")
    }

    func testTriggerModePersistence() throws {
        let fixture = try ContextHUDPreferenceFixture()
        defer { fixture.remove() }
        fixture.preferences.contextHUDTriggerMode = .tapToToggle
        XCTAssertEqual(fixture.defaults.string(forKey: "KeyPath.ContextHUD.TriggerMode"), "tapToToggle")
    }

    func testDisplayModeAllCasesExist() {
        XCTAssertEqual(ContextHUDDisplayMode.allCases, [.overlayOnly, .hudOnly, .both, .none])
    }

    func testTriggerModeAllCasesExist() {
        XCTAssertEqual(ContextHUDTriggerMode.allCases.count, 2)
    }

    func testDisplayModeDisplayNames() {
        XCTAssertEqual(ContextHUDDisplayMode.overlayOnly.displayName, "Keyboard")
        XCTAssertEqual(ContextHUDDisplayMode.hudOnly.displayName, "Shortcut List")
        XCTAssertEqual(ContextHUDDisplayMode.both.displayName, "Both")
    }

    func testTriggerModeDisplayNames() {
        XCTAssertEqual(ContextHUDTriggerMode.holdToShow.displayName, "While I hold it")
        XCTAssertEqual(ContextHUDTriggerMode.tapToToggle.displayName, "For one key")
    }
}
