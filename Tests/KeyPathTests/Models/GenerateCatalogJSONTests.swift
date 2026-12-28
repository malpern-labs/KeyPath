import AppKit
import Foundation
@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

final class ExternalizedDataTests: XCTestCase {
    // MARK: - Colorway JSON

    func test_colorwaysJSONLoadsCorrectly() throws {
        XCTAssertEqual(Set(GMKColorway.all.map(\.id)).count, GMKColorway.all.count)
        XCTAssertEqual(
            Array(GMKColorway.picker.map(\.id)),
            [
                "default",
                "olivia-light",
                "botanical",
                "mizu",
                "nautilus",
                "laser",
                "carbon",
                "pulse",
                "oblivion",
                "serika",
                "bento",
                "dots-dark",
                "9009",
                "modern-dolch",
                "hyperfuse",
                "dolch",
                "skiidata",
                "red-samurai",
                "godspeed",
                "taro",
                "camping"
            ]
        )
        for theme in GMKColorway.picker.dropFirst() {
            let printStyle = try XCTUnwrap(theme.atlas)
            for symbol in Set(printStyle.symbols.values) {
                XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), "\(theme.id) needs \(symbol)")
            }
            XCTAssertEqual(printStyle.secondary("Q"), ["laser", "bento", "serika"].contains(theme.id) ? "た" : nil)
            XCTAssertEqual(theme.sourceURL?.hasPrefix("https://malpern.github.io/keyboard-photo-atlas/#"), true)
            for color in [theme.alphaBase, theme.modBase, theme.accentBase, theme.alphaLegend, theme.modLegend, theme.accentLegend] + printStyle.overrides.values.flatMap({ [$0.base, $0.ink] }) {
                XCTAssertNotNil(color.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression), theme.id)
            }
        }
        for (id, code, expected) in [
            ("olivia-light", 49, "#e8bcae"), ("mizu", 36, "#fafafa"), ("9009", 53, "#d99c92"),
            ("carbon", 96, "#ed6b21"), ("carbon", 122, "#575d5e"), ("nautilus", 123, "#1f2a44"),
            ("hyperfuse", 123, "#532b72"), ("camping", 49, "#eee2d0")
        ] {
            XCTAssertEqual(GMKColorway.find(id: id)?.paint(code: UInt16(code), modifier: true)?.base, expected, id)
        }
        let dots = try XCTUnwrap(GMKColorway.find(id: "dots-dark"))
        XCTAssertEqual(dots.paint(code: 56, modifier: true)?.ink, "#fac53d")
        XCTAssertEqual(dots.paint(code: 36, modifier: true)?.ink, "#4fc491")
        XCTAssertNil(GMKColorway.default.paint(code: 49, modifier: true))
    }

    func test_colorwayDefaultExists() {
        XCTAssertEqual(GMKColorway.default.id, "default")
        XCTAssertEqual(GMKColorway.default.alphaBase, "#141414")
    }

    func test_colorwayFindByID() {
        XCTAssertNotNil(GMKColorway.find(id: "olivia-dark"))
        XCTAssertNotNil(GMKColorway.find(id: "laser"))
        XCTAssertNotNil(GMKColorway.find(id: "dots"))
        XCTAssertNil(GMKColorway.find(id: "nonexistent"))
    }

    func test_colorwayDotsConfig() throws {
        let dots = try XCTUnwrap(GMKColorway.find(id: "dots"))
        XCTAssertEqual(dots.legendStyle, .dots)
        XCTAssertNotNil(dots.dotsConfig)
        XCTAssertEqual(dots.dotsConfig?.colorMode, .rainbow)
    }

    func test_colorwayNoveltyConfig() throws {
        let olivia = try XCTUnwrap(GMKColorway.find(id: "olivia-dark"))
        XCTAssertEqual(olivia.noveltyConfig.escNovelty, "♥")
        XCTAssertTrue(olivia.noveltyConfig.useAccentColor)

        let wob = try XCTUnwrap(GMKColorway.find(id: "wob"))
        XCTAssertNil(wob.noveltyConfig.escNovelty)
    }

    // MARK: - Rule Collection Catalog JSON

    func test_catalogJSONLoadsCorrectly() {
        let catalog = RuleCollectionCatalog()
        let collections = catalog.defaultCollections()
        XCTAssertEqual(collections.count, 23, "Expected 23 collections in catalog")
    }

    func test_catalogContainsExpectedCollections() {
        let catalog = RuleCollectionCatalog()
        let collections = catalog.defaultCollections()
        let ids = Set(collections.map(\.id))

        XCTAssertTrue(ids.contains(RuleCollectionIdentifier.macFunctionKeys))
        XCTAssertTrue(ids.contains(RuleCollectionIdentifier.vimNavigation))
        XCTAssertTrue(ids.contains(RuleCollectionIdentifier.capsLockRemap))
        XCTAssertTrue(ids.contains(RuleCollectionIdentifier.homeRowMods))
        XCTAssertTrue(ids.contains(RuleCollectionIdentifier.numpadLayer))
        XCTAssertTrue(ids.contains(RuleCollectionIdentifier.windowSnapping))
        XCTAssertTrue(ids.contains(RuleCollectionIdentifier.launcher))
    }

    func test_catalogMappingCounts() {
        let catalog = RuleCollectionCatalog()
        let collections = catalog.defaultCollections()
        let byID = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0) })

        XCTAssertEqual(byID[RuleCollectionIdentifier.macFunctionKeys]?.mappings.count, 12)
        XCTAssertEqual(byID[RuleCollectionIdentifier.vimNavigation]?.mappings.count, 17)
        XCTAssertEqual(byID[RuleCollectionIdentifier.numpadLayer]?.mappings.count, 16)
    }

    func test_catalogLauncherCollection() {
        let catalog = RuleCollectionCatalog()
        let launcher = catalog.launcherCollection()
        XCTAssertEqual(launcher.id, RuleCollectionIdentifier.launcher)
        XCTAssertEqual(launcher.name, "Quick Launcher")
    }

    func test_catalogUpgradePreservesUserState() throws {
        let catalog = RuleCollectionCatalog()
        var existing = try XCTUnwrap(catalog.defaultCollections().first { $0.id == RuleCollectionIdentifier.capsLockRemap })
        existing.isEnabled = false

        let upgraded = catalog.upgradedCollection(from: existing)
        XCTAssertFalse(upgraded.isEnabled)
        XCTAssertEqual(upgraded.name, "Caps Lock Remap")
    }

    func test_catalogCollectionsRoundTrip() throws {
        let catalog = RuleCollectionCatalog()
        let collections = catalog.defaultCollections()

        let encoder = JSONEncoder()
        let data = try encoder.encode(collections)
        let decoded = try JSONDecoder().decode([RuleCollection].self, from: data)

        XCTAssertEqual(decoded.count, collections.count)
        for (original, round) in zip(collections, decoded) {
            XCTAssertEqual(original.id, round.id)
            XCTAssertEqual(original.name, round.name)
            XCTAssertEqual(original.mappings.count, round.mappings.count)
        }
    }
}
