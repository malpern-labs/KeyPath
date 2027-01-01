import AppKit
@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

/// Every Mapper action, in every place a key's meaning can come from: Base, another
/// layer, a layer whose pack blocks unused keys, and a key a pack already changes.
/// Each step saves through the Mapper, then types the key through the real engine.
@MainActor
final class MapperCombinationTests: KeyPathTestCase {
    /// Where the edited key (F) sits, and what it typed before the edit.
    private enum Place: String, CaseIterable {
        /// F has nothing on it.
        case base
        /// F has no rule on Navigation, and Base turns it into X.
        case layerOverBaseRemap
        /// F has no rule on Navigation, and a Base pack turns it into P.
        case layerOverBasePack
        /// Vim Navigation blocks keys it does not use.
        case layerWithBlockingPack
        /// An enabled pack turns F into P, and G into Q.
        case packKey

        var layer: RuleCollectionLayer {
            switch self {
            case .base, .packKey: .base
            case .layerOverBaseRemap, .layerOverBasePack, .layerWithBlockingPack: .navigation
            }
        }
    }

    /// What F sends for one, two and three taps, and for a long press.
    private struct Typing: Equatable, CustomStringConvertible {
        var tap: [String]
        var double: [String]
        var triple: [String]
        var hold: [String]

        /// A key with one action repeats it.
        init(plain key: String) {
            tap = [key]
            double = [key, key]
            triple = [key, key, key]
            hold = [key]
        }

        init(tap: [String], double: [String], triple: [String], hold: [String]) {
            (self.tap, self.double, self.triple, self.hold) = (tap, double, triple, hold)
        }

        var description: String {
            "tap=\(tap) double=\(double) triple=\(triple) hold=\(hold)"
        }
    }

    @MainActor
    private struct Fixture {
        let place: Place
        let coordinator: RuntimeCoordinator
        let service: ConfigurationService
        let simulator: SimulatorService

        var manager: RuleCollectionsManager {
            coordinator.ruleCollectionsManager
        }

        var config: String {
            (try? String(contentsOfFile: service.configurationPath, encoding: .utf8)) ?? ""
        }
    }

    private func makeFixture(_ place: Place) async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("combinations-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let collections = RuleCollectionStore.testStore(at: directory.appendingPathComponent("RuleCollections.json"))
        let rules = CustomRulesStore.testStore(at: directory.appendingPathComponent("CustomRules.json"))
        let service = ConfigurationService.sessionTestService(
            configDirectory: directory.path, ruleCollectionStore: collections, customRulesStore: rules
        )
        let manager = RuleCollectionsManager(ruleCollectionStore: collections, customRulesStore: rules, configurationService: service)
        manager.ruleCollections = try packs(for: place)
        manager.customRules = place == .layerOverBaseRemap ? [CustomRule(input: "f", action: .keystroke(key: "x"))] : []
        try await service.saveRuleState(
            ruleCollections: manager.ruleCollections, customRules: manager.customRules,
            collectionStore: collections, customStore: rules
        )
        let coordinator = RuntimeCoordinator(injectedConfigurationService: service, injectedRuleCollectionsManager: manager)
        // After the coordinator, which installs its own.
        manager.onRulesChanged = { ReloadResult(success: true, response: nil, errorMessage: nil, disposition: .applied) }
        return try Fixture(
            place: place,
            coordinator: coordinator,
            service: service,
            simulator: SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        )
    }

    private func packs(for place: Place) throws -> [RuleCollection] {
        switch place {
        case .base:
            return []
        case .layerOverBasePack:
            return try packs(for: .layerOverBaseRemap) + packs(for: .packKey)
        case .layerOverBaseRemap:
            return [RuleCollection(
                id: UUID(), name: "Layer", summary: "", category: .custom,
                mappings: [KeyMapping(input: "g", action: .keystroke(key: "q"))], isEnabled: true, targetLayer: .navigation,
                momentaryActivator: MomentaryActivator(input: "space", targetLayer: .navigation), configuration: .list
            )]
        case .layerWithBlockingPack:
            var vim = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first {
                $0.id == RuleCollectionIdentifier.vimNavigation
            })
            vim.isEnabled = true
            return [vim]
        case .packKey:
            return [RuleCollection(
                id: UUID(), name: "Pack", summary: "", category: .custom,
                mappings: [KeyMapping(input: "f", action: .keystroke(key: "p")), KeyMapping(input: "g", action: .keystroke(key: "q"))],
                isEnabled: true, configuration: .list
            )]
        }
    }

    /// Select F on the place's layer, showing `output` as the overlay would.
    private func mapper(_ fixture: Fixture, showing output: String) -> MapperViewModel {
        let vm = MapperViewModel()
        vm.kanataManager = fixture.coordinator
        vm.setLayer(fixture.place.layer.kanataName)
        vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: output)
        vm.reloadStoredBehavior(kanataManager: fixture.coordinator)
        return vm
    }

    private func pressed(_ script: String, _ fixture: Fixture, onLayer: Bool) async throws -> [String] {
        let content = onLayer ? "d:spc t:300 \(script) u:spc t:50" : script
        let result = try await fixture.simulator.simulateRaw(simContent: content, configPath: fixture.service.configurationPath)
        return result.events.compactMap { event in
            guard case let .output(_, action, key) = event, action == .press else { return nil }
            return key.lowercased()
        }
    }

    private func typing(_ fixture: Fixture, key: String = "f", layer: RuleCollectionLayer? = nil) async throws -> Typing {
        let onLayer = (layer ?? fixture.place.layer) != .base
        let tap = "d:\(key) t:20 u:\(key)"
        return try await Typing(
            tap: pressed("\(tap) t:500", fixture, onLayer: onLayer),
            double: pressed("\(tap) t:40 \(tap) t:500", fixture, onLayer: onLayer),
            triple: pressed("\(tap) t:40 \(tap) t:40 \(tap) t:500", fixture, onLayer: onLayer),
            hold: pressed("d:\(key) t:400 u:\(key) t:200", fixture, onLayer: onLayer)
        )
    }

    private func forEachPlace(_ body: (Fixture) async throws -> Void) async throws {
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            for place in Place.allCases {
                try await body(makeFixture(place))
            }
        }
    }

    // MARK: - Tests

    /// The rest of this suite only means something if each place starts out different.
    func testEachPlaceStartsAsDescribed() async throws {
        try await forEachPlace { fixture in
            let expected = switch fixture.place {
            case .base: Typing(plain: "f")
            case .layerOverBaseRemap: Typing(plain: "x")
            case .layerWithBlockingPack: Typing(tap: [], double: [], triple: [], hold: [])
            case .layerOverBasePack, .packKey: Typing(plain: "p")
            }
            let actual = try await typing(fixture)
            XCTAssertEqual(actual, expected, fixture.place.rawValue)
        }
    }

    /// Tap reads F in the Mapper, then gains and loses each behavior.
    func testAddingRemovingAndUndoingEachBehavior() async throws {
        let hold = Typing(tap: ["f"], double: ["f", "f"], triple: ["f", "f", "f"], hold: ["lctl"])
        let double = Typing(tap: ["f"], double: ["tab"], triple: ["tab", "f"], hold: ["f"])
        var placesWherePacksTurnedOff: Set<Place> = []
        for (behavior, action, withBehavior) in [(AddedBehavior.hold, "lctl", hold), (.multiTap(2), "tab", double)] {
            try await forEachPlace { fixture in
                let place = "\(fixture.place.rawValue) \(behavior)"
                let before = try await typing(fixture)
                let configBefore = fixture.config
                let packsBefore = fixture.manager.ruleCollections.filter(\.isEnabled)
                var undo: RuleCollectionsManager.RemapUndo?

                let vm = mapper(fixture, showing: "f")
                vm.onRemapApplied = { [weak vm] _, _, applied in
                    undo = applied
                    vm?.undoLastRemap = PendingUndo {}
                }
                vm.setAddedAction(action, for: behavior)
                await vm.save(kanataManager: fixture.coordinator)
                var actual = try await typing(fixture)
                XCTAssertEqual(actual, withBehavior, "\(place): added. \(vm.statusMessage ?? "")")

                // A new behavior offers practice, and says which pack it turned off.
                let packsOn = Set(fixture.manager.ruleCollections.filter(\.isEnabled).map(\.id))
                let turnedOff = packsBefore.filter { !packsOn.contains($0.id) }
                if !turnedOff.isEmpty { placesWherePacksTurnedOff.insert(fixture.place) }
                /// The drawer refreshes the key as soon as the save lands.
                @MainActor func refresh() {
                    vm.setInputFromKeyClick(keyCode: 3, inputLabel: "f", outputLabel: "f")
                    vm.reloadStoredBehavior(kanataManager: fixture.coordinator)
                }
                refresh()
                XCTAssertTrue(vm.statusWaitsForAnswer, "\(place): \(vm.statusMessage ?? "")")
                let tryIt = try XCTUnwrap(vm.tryIt, place)
                XCTAssertEqual(tryIt.behavior, behavior, place)
                XCTAssertEqual(tryIt.actions[tryIt.goal].kanataOutput, action, place)
                for pack in turnedOff {
                    XCTAssertEqual(vm.statusMessage?.contains(pack.name), true, place)
                }
                let configBeforePractice = fixture.config
                vm.startPractice(tryIt)
                refresh()
                XCTAssertTrue(vm.isPracticing && vm.statusUndo != nil, "\(place): practice keeps Undo in reach")
                XCTAssertEqual(fixture.config, configBeforePractice, place)
                vm.showTransientStatus("Remap undone")
                XCTAssertFalse(vm.statusWaitsForAnswer, "\(place): a newer message must not offer to undo")
                XCTAssertNil(vm.tryIt, "\(place): a newer message ends practice")

                // On request, practice has no change to undo, and saving again does not offer it.
                vm.startPractice(tryIt)
                XCTAssertTrue(vm.isPracticing && vm.statusUndo == nil, place)
                await vm.save(kanataManager: fixture.coordinator)
                XCTAssertNil(vm.tryIt, "\(place): nothing new was added")
                vm.startPractice(tryIt)
                vm.setInputFromKeyClick(keyCode: 5, inputLabel: "g", outputLabel: "g")
                XCTAssertNil(vm.tryIt, "\(place): another key ends practice")
                refresh()

                let saveUndo = try XCTUnwrap(undo, place)
                var undone = await fixture.manager.undoRemap(saveUndo)
                XCTAssertTrue(undone, place)
                vm.startPractice(tryIt)
                refresh()
                XCTAssertNil(vm.tryIt, "\(place): practice ends when the behavior is gone")
                actual = try await typing(fixture)
                XCTAssertEqual(actual, before, "\(place): add undone")
                XCTAssertEqual(fixture.config, configBefore, "\(place): add undone")

                let again = mapper(fixture, showing: "f")
                again.onRemapApplied = { _, _, applied in undo = applied }
                again.setAddedAction(action, for: behavior)
                await again.save(kanataManager: fixture.coordinator)
                undo = nil
                let removed = await again.removeBehavior(behavior, kanataManager: fixture.coordinator)
                XCTAssertTrue(removed, "\(place): \(again.statusMessage ?? "")")
                actual = try await typing(fixture)
                XCTAssertEqual(actual, Typing(plain: "f"), "\(place): removed")

                let removeUndo = try XCTUnwrap(undo, place)
                undone = await fixture.manager.undoRemap(removeUndo)
                XCTAssertTrue(undone, place)
                actual = try await typing(fixture)
                XCTAssertEqual(actual, withBehavior, "\(place): removal undone")
            }
        }
        XCTAssertTrue(placesWherePacksTurnedOff.contains(.packKey), "\(placesWherePacksTurnedOff)")
    }

    func testTripleTapComesAndGoesOnTopOfDoubleTap() async throws {
        try await forEachPlace { fixture in
            let place = fixture.place.rawValue
            let vm = mapper(fixture, showing: "f")
            vm.setAddedAction("tab", for: .multiTap(2))
            vm.setAddedAction("ret", for: .multiTap(3))
            await vm.save(kanataManager: fixture.coordinator)
            var actual = try await typing(fixture)
            XCTAssertEqual(actual, Typing(tap: ["f"], double: ["tab"], triple: ["ret"], hold: ["f"]), "\(place): \(vm.statusMessage ?? "")")

            for count in [3, 2] {
                let removed = await vm.removeBehavior(.multiTap(count), kanataManager: fixture.coordinator)
                XCTAssertTrue(removed, "\(place): \(vm.statusMessage ?? "")")
            }
            actual = try await typing(fixture)
            XCTAssertEqual(actual, Typing(plain: "f"), place)
        }
    }

    /// Changing Tap keeps Hold, and removing Hold keeps the new Tap.
    func testChangingTapUnderAHold() async throws {
        try await forEachPlace { fixture in
            let place = fixture.place.rawValue
            let vm = mapper(fixture, showing: "f")
            vm.setAddedAction("lctl", for: .hold)
            await vm.save(kanataManager: fixture.coordinator)

            let changed = mapper(fixture, showing: "z")
            await changed.save(kanataManager: fixture.coordinator)
            var actual = try await typing(fixture)
            XCTAssertEqual(actual, Typing(tap: ["z"], double: ["z", "z"], triple: ["z", "z", "z"], hold: ["lctl"]), "\(place): \(changed.statusMessage ?? "")")

            let removed = await changed.removeBehavior(.hold, kanataManager: fixture.coordinator)
            XCTAssertTrue(removed, "\(place): \(changed.statusMessage ?? "")")
            actual = try await typing(fixture)
            XCTAssertEqual(actual, Typing(plain: "z"), place)
        }
    }

    /// Off Base, F typing F is a real choice and not "nothing to save".
    func testAKeyOnALayerCanBeSetToTypeItself() async throws {
        try await forEachPlace { fixture in
            let before = try await typing(fixture)
            let vm = mapper(fixture, showing: "f")
            await vm.save(kanataManager: fixture.coordinator)
            let actual = try await typing(fixture)
            let place = "\(fixture.place.rawValue): \(vm.statusMessage ?? "")"
            switch fixture.place {
            case .layerOverBaseRemap, .layerOverBasePack, .layerWithBlockingPack:
                XCTAssertEqual(actual, Typing(plain: "f"), place)
            case .base, .packKey:
                // Nothing to change, or a pack's key: refused with the reason.
                XCTAssertTrue(vm.statusIsError, place)
                XCTAssertEqual(actual, before, place)
                XCTAssertEqual(vm.statusMessage?.contains("pack"), fixture.place == .packKey, place)
            }
        }
    }

    func testAPackKeyOnALayerIsRefusedWithTheReason() async throws {
        try SessionBridgeTestFixture.requireAvailable()
        try await BackendCapabilityProfile.$testOverride.withValue(SessionBridgeTestFixture.profile) {
            let fixture = try await makeFixture(.layerWithBlockingPack)
            let before = try await typing(fixture, key: "h")
            let vm = MapperViewModel()
            vm.kanataManager = fixture.coordinator
            vm.setLayer("nav")
            vm.setInputFromKeyClick(keyCode: 4, inputLabel: "h", outputLabel: "h")
            await vm.save(kanataManager: fixture.coordinator)
            XCTAssertTrue(vm.statusIsError)
            XCTAssertEqual(vm.statusMessage?.contains("pack"), true, vm.statusMessage ?? "")
            let after = try await typing(fixture, key: "h")
            XCTAssertEqual(after, before)
        }
    }

    func testAChangedKeyCanBeSetBackToTypeItself() async throws {
        try await forEachPlace { fixture in
            await mapper(fixture, showing: "z").save(kanataManager: fixture.coordinator)
            var actual = try await typing(fixture)
            XCTAssertEqual(actual, Typing(plain: "z"), fixture.place.rawValue)

            var undo: RuleCollectionsManager.RemapUndo?
            let vm = mapper(fixture, showing: "f")
            vm.onRemapApplied = { _, _, applied in undo = applied }
            await vm.save(kanataManager: fixture.coordinator)
            actual = try await typing(fixture)
            XCTAssertEqual(actual, Typing(plain: "f"), "\(fixture.place.rawValue): \(vm.statusMessage ?? "")")
            // On Base no rule is left that could clash with a pack later.
            let hasRule = fixture.manager.customRules.contains { $0.input == "f" && $0.targetLayer == fixture.place.layer }
            XCTAssertEqual(hasRule, fixture.place.layer != .base, fixture.place.rawValue)

            let undone = try await fixture.manager.undoRemap(XCTUnwrap(undo, fixture.place.rawValue))
            XCTAssertTrue(undone, fixture.place.rawValue)
            actual = try await typing(fixture)
            XCTAssertEqual(actual, Typing(plain: "z"), "\(fixture.place.rawValue): undone")
        }
    }

    /// Editing F on a layer leaves Base alone, and leaves G alone everywhere. The
    /// exception: editing a key an enabled pack uses turns that pack off, and Undo
    /// turns it back on.
    func testEditingOneKeyLeavesTheOthersAlone() async throws {
        try await forEachPlace { fixture in
            let place = fixture.place.rawValue
            let neighbor = try await typing(fixture, key: "g")
            let onBase = try await typing(fixture, layer: .base)
            var undo: RuleCollectionsManager.RemapUndo?

            let vm = mapper(fixture, showing: "f")
            vm.onRemapApplied = { _, _, applied in undo = applied }
            vm.setAddedAction("lctl", for: .hold)
            await vm.save(kanataManager: fixture.coordinator)

            let after = try await typing(fixture, key: "g")
            XCTAssertEqual(after, fixture.place == .packKey ? Typing(plain: "g") : neighbor, "\(place): G")
            // Turning a pack off is never silent.
            XCTAssertEqual(vm.statusMessage?.contains("Turned off"), fixture.place == .packKey, place)
            XCTAssertEqual(vm.statusMessage?.hasSuffix(": Pack"), fixture.place == .packKey, place)
            if fixture.place.layer != .base {
                let onBaseAfter = try await typing(fixture, layer: .base)
                XCTAssertEqual(onBaseAfter, onBase, "\(place): F changed on Base")
            }

            let undone = try await fixture.manager.undoRemap(XCTUnwrap(undo, place))
            XCTAssertTrue(undone, place)
            let restored = try await typing(fixture, key: "g")
            XCTAssertEqual(restored, neighbor, "\(place): G after undo")
        }
    }
}
