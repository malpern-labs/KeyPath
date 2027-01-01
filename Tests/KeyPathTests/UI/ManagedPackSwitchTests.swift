@testable import KeyPathAppKit
import XCTest

final class ManagedPackSwitchTests: XCTestCase {
    @MainActor
    func testAManagedPacksSwitchFollowsItsRules() {
        // Home Row Navigation System turns Home Row Arrows off but keeps Home Row Mods on.
        XCTAssertFalse(PackDetailView.showsAsOn(isInstalled: true, isManaged: true, rulesAreOn: false))
        XCTAssertTrue(PackDetailView.showsAsOn(isInstalled: true, isManaged: true, rulesAreOn: true))
        // On its own, the switch is the pack's, which may be mid-change.
        XCTAssertTrue(PackDetailView.showsAsOn(isInstalled: true, isManaged: false, rulesAreOn: false))
        XCTAssertFalse(PackDetailView.showsAsOn(isInstalled: false, isManaged: false, rulesAreOn: nil))
    }
}
