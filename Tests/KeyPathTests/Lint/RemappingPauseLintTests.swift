import Foundation
import XCTest

/// Remapping is stopped with `ServiceLifecycleCoordinator.stop(for:)`, which needs a named pause that remembers it
/// was on, or with `turnOff`, a person's own choice. Updates, Uninstall, home row practice and Caps Lock changes each
/// once had to remember that themselves, and some left it off. The general stop is private to the coordinator, so the
/// compiler refuses a third way, apart from the two steps below, which its second file has to reach.
final class RemappingPauseLintTests: XCTestCase {
    func testOnlyTheCoordinatorUsesItsInnerStops() throws {
        try LintScanner.assertNone(
            [#"\bstopSession(Admitted|Runtime)\("#], in: ["Sources"],
            except: ["ServiceLifecycleCoordinator.swift", "ServiceLifecycleCoordinator+SessionRuntime.swift"],
            planted: ["_ = await lifecycle.stopSessionRuntime()", "await owner.stopSessionAdmitted(reason: \"x\")"],
            "Use stop(for:) with a named pause, or turnOff for a person's own choice."
        )
    }

    /// It was armed once, two seconds after launch, so access given later left it off.
    func testTheEmergencyStopIsArmedWheneverRemappingStarts() throws {
        let app = try String(contentsOf: LintScanner.path("Sources/KeyPathAppKit/App.swift"), encoding: .utf8)
        XCTAssertNotNil(app.range(of: #"onRemappingStarted = [^}]*startEmergencyMonitoringIfPermitted\(\)"#, options: .regularExpression))
    }
}
