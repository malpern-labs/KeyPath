@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

@MainActor
final class PackKeyGlowTests: XCTestCase {
    private func pack(_ id: UUID, on: Bool) throws -> RuleCollection {
        var pack = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == id })
        pack.isEnabled = on
        return pack
    }

    /// Only a pack turned on since the last look lights its keys: not the first
    /// look after launch, not a pack that was already on, not one turned off.
    func testOnlyAPackJustTurnedOnIsNew() throws {
        let caps = try pack(RuleCollectionIdentifier.capsLockRemap, on: true)
        let functionKeys = try pack(RuleCollectionIdentifier.macFunctionKeys, on: true)
        let off = try pack(RuleCollectionIdentifier.macFunctionKeys, on: false)

        let cases: [(String, [RuleCollection], Set<UUID>?, [UUID])] = [
            ("first look after launch", [caps, functionKeys], nil, []),
            ("already on", [caps, functionKeys], [caps.id, functionKeys.id], []),
            ("one turned on", [caps, functionKeys], [caps.id], [functionKeys.id]),
            ("one turned off", [caps, off], [caps.id, off.id], [])
        ]
        for (name, collections, known, expected) in cases {
            XCTAssertEqual(PackKeyGlow.newlyEnabled(collections, known: known).map(\.id), expected, name)
        }
    }

    /// The keys lit are the ones the pack changes, whatever kind of pack it is.
    func testThePackLightsTheKeysItChanges() throws {
        let code = KeyboardVisualizationViewModel.kanataNameToKeyCode
        let cases: [(UUID, [String])] = [
            (RuleCollectionIdentifier.capsLockRemap, ["caps"]),
            (RuleCollectionIdentifier.backupCapsLock, ["lsft", "rsft"]),
            (RuleCollectionIdentifier.macFunctionKeys, (1 ... 12).map { "f\($0)" })
        ]
        for (id, keys) in cases {
            let pack = try pack(id, on: true)
            XCTAssertEqual(PackKeyGlow.keyCodes(for: [pack]), Set(keys.compactMap { code($0) }), pack.name)
            XCTAssertEqual(PackKeyGlow.keyCodes(for: [pack]).count, keys.count, pack.name)
        }
        XCTAssertTrue(PackKeyGlow.keyCodes(for: []).isEmpty)
    }

    /// A pack turned on in Settings, where the overlay is hidden, lights its keys
    /// when the overlay comes back, and only once.
    func testKeysWaitForAHiddenOverlay() {
        let hidden = PackKeyGlow.lightNow(waiting: [4, 38], overlayShowing: false)
        XCTAssertEqual(hidden.light, [])
        XCTAssertEqual(hidden.waiting, [4, 38])
        let back = PackKeyGlow.lightNow(waiting: hidden.waiting, overlayShowing: true)
        XCTAssertEqual(back.light, [4, 38])
        XCTAssertEqual(back.waiting, [])
    }

    func testReduceMotionHoldsTheLightLongerInsteadOfMovingIt() {
        XCTAssertEqual(PackKeyGlow.duration(reduceMotion: false), .milliseconds(1200))
        XCTAssertEqual(PackKeyGlow.duration(reduceMotion: true), .seconds(2))
    }
}
