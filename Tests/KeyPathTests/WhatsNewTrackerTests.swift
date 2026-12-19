@testable import KeyPathAppKit
import XCTest

@MainActor
final class WhatsNewTrackerTests: XCTestCase {
    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "WhatsNewTrackerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testFirstLaunchRecordsEvenAReleaseWithNotesSilently() throws {
        let defaults = try isolatedDefaults()
        XCTAssertNil(WhatsNewTracker.pendingRelease(currentVersion: "1.0.0-beta1", defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "KeyPath.lastSeenVersion"), "1.0.0-beta1")
    }

    func testQuietUpdatesNeverBorrowNotesFromAnotherVersion() throws {
        let defaults = try isolatedDefaults()
        WhatsNewTracker.markAsSeen("1.5.2", defaults: defaults)
        for version in ["1.6.0", "1.6.0-beta1", "1.0.0-beta10"] {
            XCTAssertNil(WhatsNewTracker.pendingRelease(currentVersion: version, defaults: defaults))
            XCTAssertEqual(defaults.string(forKey: "KeyPath.lastSeenVersion"), version)
        }
    }

    func testMissingBundleVersionPreservesLastSeenVersion() throws {
        let defaults = try isolatedDefaults()
        WhatsNewTracker.markAsSeen("1.5.2", defaults: defaults)
        XCTAssertNil(WhatsNewTracker.pendingRelease(currentVersion: nil, defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "KeyPath.lastSeenVersion"), "1.5.2")
    }

    func testUpdateWithExactNotesRemainsPendingUntilDismissed() throws {
        let defaults = try isolatedDefaults()
        WhatsNewTracker.markAsSeen("0.9.0", defaults: defaults)
        let version = "1.0.0-beta1"
        let release = try XCTUnwrap(WhatsNewTracker.pendingRelease(currentVersion: version, defaults: defaults))
        XCTAssertEqual(release.version, version)
        XCTAssertFalse(release.features.isEmpty)
        XCTAssertEqual(defaults.string(forKey: "KeyPath.lastSeenVersion"), "0.9.0")
        WhatsNewTracker.markAsSeen(release.version, defaults: defaults)
        XCTAssertNil(WhatsNewTracker.pendingRelease(currentVersion: version, defaults: defaults))
    }
}
