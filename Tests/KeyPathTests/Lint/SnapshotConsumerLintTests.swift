import Foundation
@preconcurrency import XCTest

/// Guards Phase 1's "one owner for OS/system evidence" rule.
///
/// `PermissionSnapshotLintTests`, `PgrepProcessDiscoveryLintTests` and
/// `SMAppServiceStatusLintTests` cover who may read each kind of evidence.
final class SnapshotConsumerLintTests: XCTestCase {
    func testCanonicalCaptureTimeoutIsOwnedBySystemValidator() throws {
        let validatorURL = LintScanner.path(
            "Sources/KeyPathWizardCore/SystemValidator.swift"
        )
        let validator = try String(contentsOf: validatorURL, encoding: .utf8)
        XCTAssertTrue(validator.contains("canonicalCaptureTimeout"))
        XCTAssertTrue(validator.contains("boundedCapture(timeout:"))
        XCTAssertTrue(validator.contains("withTimeout(.seconds(timeout), cancellation: .returnImmediately"))

        let wizardURL = LintScanner.path(
            "Sources/KeyPathInstallationWizard/Core/WizardOperationsUIExtension.swift"
        )
        let stateDetection = try LintScanner.functionBody(named: "stateDetection", in: wizardURL)
        XCTAssertFalse(
            stateDetection.contains("withThrowingTaskGroup"),
            "Wizard state detection must consume SystemValidator timeout evidence, not race a client watchdog."
        )
    }

    func testValidatorDelegatesPermissionFreshnessToProvider() throws {
        let capture = try LintScanner.functionBody(
            named: "captureSessionSnapshot",
            in: LintScanner.path("Sources/KeyPathWizardCore/SystemValidator.swift")
        )

        XCTAssertTrue(capture.contains("case .cached: await systemStateProvider.currentPermissionSnapshot()"))
        XCTAssertTrue(capture.contains("case .fresh: await systemStateProvider.refreshPermissionSnapshot()"))
    }

    func testInstallerEnginePreservesMatrixEvidenceThroughSystemSnapshotBridge() throws {
        let body = try LintScanner.functionBody(
            named: "inspectSystem",
            in: LintScanner.path("Sources/KeyPathInstallationWizard/Core/InstallerEngine.swift")
        )
        XCTAssertTrue(
            body.contains("SystemContext(snapshot: snapshot)"),
            "InstallerEngine.inspectSystem() must use the canonical SystemSnapshot projection."
        )

        let typesURL = LintScanner.path(
            "Sources/KeyPathInstallationWizard/Core/InstallerEngineTypes.swift"
        )
        let typesSource = try String(contentsOf: typesURL, encoding: .utf8)
        guard let projectionStart = typesSource.range(of: "public init(snapshot: SystemSnapshot)"),
              let projectionEnd = typesSource.range(
                  of: "/// Empty/fallback context",
                  range: projectionStart.lowerBound ..< typesSource.endIndex
              )
        else {
            return XCTFail("Could not locate the canonical SystemSnapshot projection")
        }
        let projection = typesSource[projectionStart.lowerBound ..< projectionEnd.lowerBound]

        for mapping in [
            "permissions: snapshot.permissions",
            "services: snapshot.health",
            "conflicts: snapshot.conflicts",
            "components: snapshot.components",
            "macOSVersion: snapshot.compatibility.macOSVersion",
            "timestamp: snapshot.timestamp",
            "captureStatus: snapshot.captureStatus",
        ] {
            XCTAssertTrue(
                projection.contains(mapping),
                """
                SystemContext.init(snapshot:) must preserve `\(mapping)` when \
                projecting canonical snapshot evidence into compatibility state.
                """
            )
        }
    }

    func testInstallerStateMatrixSnapshotInitializerDoesNotDefaultEvidence() throws {
        let fileURL = LintScanner.path("Sources/KeyPathInstallationWizard/Core/InstallerStateMatrix.swift")
        let contents = try String(contentsOf: fileURL, encoding: .utf8)

        guard let initStart = contents.range(of: "public init(")?.lowerBound,
              let bodyStart = contents[initStart...].firstIndex(of: "{")
        else {
            XCTFail("Could not find InstallerStateMatrixSnapshot public initializer")
            return
        }

        let signature = String(contents[initStart ..< bodyStart])

        XCTAssertFalse(
            signature.contains(" = "),
            """
            InstallerStateMatrixSnapshot production construction must spell out \
            every evidence field. Defaulting omitted matrix evidence back to \
            healthy values reopens the false-green bug class.
            """
        )
    }

    func testCLIInstallerConsumesEngineOwnedFinalSnapshot() throws {
        let fileURL = LintScanner.path("Sources/KeyPathCLISupport/SystemFacade.swift")
        let source = try String(contentsOf: fileURL, encoding: .utf8)

        XCTAssertEqual(
            source.components(separatedBy: "finalContext: report.finalContext").count - 1,
            2,
            "CLI install and repair must consume the final context captured by InstallerEngine."
        )
        XCTAssertFalse(
            source.contains("report.success ? await engine.inspectSystem() : nil"),
            "CLI clients must not race the engine-owned post-execution snapshot with a second observer."
        )
    }
}
