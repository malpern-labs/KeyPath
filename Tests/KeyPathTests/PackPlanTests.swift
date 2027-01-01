import Foundation
@testable import KeyPathRulesCore
import XCTest

final class PackPlanTests: XCTestCase {
    /// Someone who already answered is not asked again, unless the setting has changed since.
    func testAnAnswerAboutASettingIsKeptUntilTheSettingChanges() throws {
        var collection = try XCTUnwrap(RuleCollectionCatalog().defaultCollections().first { $0.id == RuleCollectionIdentifier.homeRowMods })
        collection.isEnabled = true
        var changed = collection
        guard case var .homeRowMods(config) = collection.configuration else { return XCTFail("unexpected configuration") }
        config.timing.holdDelay += 10
        changed.configuration = .homeRowMods(config)
        var off = collection
        off.isEnabled = false

        for answer in [true, false] {
            let decision = PackInstallPreview.ManagedSettingDecision(previousConfiguration: collection.configuration, useRecommended: answer)
            XCTAssertEqual(PackPlan.reviewedManagedSetting(decision, for: collection), answer)
            XCTAssertNil(PackPlan.reviewedManagedSetting(decision, for: changed))
            XCTAssertNil(PackPlan.reviewedManagedSetting(decision, for: off))
        }
        XCTAssertNil(PackPlan.reviewedManagedSetting(nil, for: collection))
    }
}
