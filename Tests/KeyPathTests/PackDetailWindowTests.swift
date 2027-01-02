@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

/// Tests for Pack Detail window sizing and pack metadata.
final class PackDetailWindowTests: XCTestCase {
    private func change(_ packID: String) -> PackChange {
        let state = PackChange.State(rules: .init(collections: [], customRules: []), packs: [:])
        return PackChange(packID: packID, before: state, after: state)
    }

    func testQuickToggleUndoesOnlyTheLatestChange() {
        let first = PackUndoBanner.Entry(change: change("first"), expectsInstalled: true, note: nil)
        let latest = PackUndoBanner.Entry(change: change("latest"), expectsInstalled: false, note: nil)
        var banner = PackUndoBanner(current: first)
        banner.current = latest
        banner.dismiss(id: first.id)
        XCTAssertNil(banner.take(id: first.id, isInstalled: false))
        XCTAssertEqual(banner.take(id: latest.id, isInstalled: false), change("latest"))
        XCTAssertNil(banner.take(id: latest.id, isInstalled: false))
    }

    func testInstallNoteKeepsUndoUntilExpiryOrAnExternalChange() {
        let entry = PackUndoBanner.Entry(change: change("caps"), expectsInstalled: true, note: "Caps Lock will use F19 instead")
        var banner = PackUndoBanner(current: entry)
        XCTAssertEqual(banner.take(id: entry.id, isInstalled: true), change("caps"))
        banner.current = entry
        banner.dismiss(id: entry.id)
        XCTAssertNil(banner.take(id: entry.id, isInstalled: true))
        banner.current = entry
        XCTAssertNil(banner.take(id: entry.id, isInstalled: false))
    }

    func testAnUndoThatWasPressedDoesNotExpireWhileItWaits() {
        let entry = PackUndoBanner.Entry(change: change("caps"), expectsInstalled: true, note: nil)
        var banner = PackUndoBanner(current: entry)
        banner.choose(id: entry.id)
        banner.dismiss(id: entry.id)
        XCTAssertEqual(banner.take(id: entry.id, isInstalled: true), change("caps"))
        XCTAssertNil(banner.take(id: entry.id, isInstalled: true))
    }

    /// A change outside the queue can turn a pack on twice, or back on after it was turned off.
    func testEveryChangeOnThePageWaitsItsTurn() throws {
        let files = ["PackDetailView.swift", "PackDetailView+PackActions.swift", "PackDetailView+Toast.swift", "PackDetailView+BindingRows.swift"]
        let source = try files.map {
            try String(contentsOf: LintScanner.path("Sources/KeyPathAppKit/UI/Gallery/\($0)"), encoding: .utf8)
        }.joined(separator: "\n")
        let outside = try NSRegularExpression(
            pattern: #"Task \{\s*(newValue \? )?(_ = )?await (install|uninstall|putBack|undoChange|resolveConflictAndInstall|saveEdit|kanataManager\.update\w+)\("#
        )
        func found(in source: String) -> [Substring] {
            outside.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { Range($0.range, in: source).map { source[$0] } }
        }
        XCTAssertEqual(found(in: "Button(\"Turn On\") { Task {\n    await install() } }").count, 1)
        XCTAssertEqual(found(in: source), [], "Use inTurn.")
        XCTAssertTrue(source.contains("inTurn { await install() }"), "the check must still find it")
    }

    func testNarrowPacksGetNarrowWindow() {
        let narrowPacks = [
            "com.keypath.pack.caps-lock-to-escape",
            "com.keypath.pack.escape-remap",
            "com.keypath.pack.delete-enhancement",
            "com.keypath.pack.backup-caps-lock",
            "com.keypath.pack.leader-key",
            "com.keypath.pack.kindavim",
        ]

        for packID in narrowPacks {
            guard let pack = PackRegistry.pack(id: packID) else {
                XCTFail("Pack \(packID) not found")
                continue
            }
            // Verify these are NOT in the wide or medium lists
            // (they should get 560px default)
            let wideIDs: Set = [
                "com.keypath.pack.vim-navigation",
                "com.keypath.pack.window-snapping",
                "com.keypath.pack.mission-control",
                "com.keypath.pack.numpad-layer",
                "com.keypath.pack.symbol-layer",
                "com.keypath.pack.fun-layer",
                "com.keypath.pack.home-row-mods",
                "com.keypath.pack.quick-launcher",
            ]
            XCTAssertFalse(wideIDs.contains(pack.id),
                           "\(pack.name) should be narrow, not wide")
        }
    }

    func testAllPacksHaveDescriptions() {
        for pack in PackRegistry.starterKit {
            XCTAssertFalse(pack.shortDescription.isEmpty,
                           "\(pack.name) missing short description")
            XCTAssertFalse(pack.tagline.isEmpty,
                           "\(pack.name) missing tagline")
        }
    }

    func testAllPacksHaveIcons() {
        for pack in PackRegistry.starterKit {
            XCTAssertFalse(pack.iconSymbol.isEmpty,
                           "\(pack.name) missing icon symbol")
        }
    }

    func testPackDependenciesUseStringIDs() {
        for pack in PackRegistry.starterKit {
            for dep in pack.dependencies {
                XCTAssertTrue(dep.packID.contains("com.keypath.pack."),
                              "Dependency \(dep.packID) should use full string ID format")
            }
        }
    }
}
