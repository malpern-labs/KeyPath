@testable import KeyPathAppKit
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// Every list of layers counts the same rules. The overlay's picker, the commands and the
/// prebuilt pictures used to forget a layer that had only custom rules.
@MainActor
final class SavedRulesTests: KeyPathTestCase {
    private func collection(_ layer: String, isEnabled: Bool = true, opens: String? = nil) -> RuleCollection {
        RuleCollection(
            name: layer, summary: "", category: .custom, mappings: [], isEnabled: isEnabled, targetLayer: .custom(layer),
            momentaryActivator: opens.map { MomentaryActivator(input: "w", targetLayer: .custom($0), sourceLayer: .navigation) }
        )
    }

    private func rule(_ layer: String, isEnabled: Bool = true) -> CustomRule {
        CustomRule(input: "a", action: .keystroke(key: "b"), isEnabled: isEnabled, targetLayer: .custom(layer))
    }

    func testLayersCountCustomRulesAndActivators() {
        let saved = SavedRules(
            collections: [collection("Work", opens: "deep"), collection("old", isEnabled: false)],
            customRules: [rule("mine"), rule("off", isEnabled: false)]
        )
        XCTAssertEqual(saved.layersInUse, ["base", "nav", "work", "deep", "mine"])
        XCTAssertEqual(saved.allLayers, ["base", "work", "deep", "mine", "old", "off"])
        XCTAssertEqual(Set(saved.enabled.map(\.targetLayer.kanataName)), ["work", "mine"])
    }

    func testCommandsListALayerThatHasOnlyCustomRules() async throws {
        let fixture = try CLIStoreFixture()
        defer { try? fixture.remove() }
        try await fixture.collections.saveCollections([])
        try await fixture.rules.saveRules([rule("mine")])
        let layers = await CollectionsFacade(store: fixture.collections).listDefinedLayers()
        XCTAssertTrue(layers.contains("mine"))
    }
}
