import Foundation
@preconcurrency import XCTest

/// Guards on the installer engine and its callers (formerly
/// InstallerDecisionPipelineLintTests; the pipeline was folded into the engine).
final class InstallerEngineLintTests: XCTestCase {
    func testEarlyInstallerExitsPreserveCorrelationEvidence() throws {
        // Every AutoFixAction has a session recipe, so runSingleAction has no
        // early no-recipe exit; the CLI's user-action exit is the one left.
        let cliSource = try String(
            contentsOf: LintScanner.path("Sources/KeyPathCLISupport/SystemFacade.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(
            cliSource.contains("planID: plan.id.uuidString")
                && cliSource.contains("beforeSnapshotID: context.snapshotID.uuidString"),
            "CLI user-action early returns must preserve plan and snapshot IDs."
        )
    }

    func testPlanningPerformsNoSystemIO() throws {
        let file = LintScanner.path("Sources/KeyPathInstallationWizard/Core/InstallerEngine.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        guard let planningStart = source.range(of: "public func makePlan("),
              let planningEnd = source.range(
                  of: "/// Execute the planned operations",
                  range: planningStart.lowerBound ..< source.endIndex
              )
        else {
            return XCTFail("Could not locate the InstallerEngine planning section")
        }

        var planningSource = String(source[planningStart.lowerBound ..< planningEnd.lowerBound])
        // The intent-to-action mapping is part of planning too.
        guard let actionsStart = source.range(of: "// MARK: - Actions and recipes"),
              let actionsEnd = source.range(of: "// MARK: - Installer Errors")
        else {
            return XCTFail("Could not locate the InstallerEngine actions section")
        }
        planningSource += source[actionsStart.lowerBound ..< actionsEnd.lowerBound]
        LintScanner.assertNone(
            [#"\b(FileManager|ServiceHealthChecker|SMAppService|URLSession)\b"#, #"\b(inspectSystem|Process)\("#],
            inText: planningSource,
            planted: ["FileManager.default.fileExists(atPath: path)", "let context = await inspectSystem()"],
            "Planning works only from the state it was given."
        )
    }

    func testTheEngineRunsOnlySessionRecipes() throws {
        let engine = LintScanner.path("Sources/KeyPathInstallationWizard/Core/InstallerEngine.swift")
        XCTAssertTrue(try String(contentsOf: engine, encoding: .utf8).contains("guard isSupportedSessionRecipe(recipe)"))
    }

    func testDriverlessMenusDoNotOfferSystemUninstall() throws {
        try LintScanner.assertNone(
            [#"\.showUninstall\b"#, #"InstallerEngine\(\)\.uninstall\("#],
            in: ["Sources/KeyPathAppKit/Core/AppMenuCommands.swift"],
            planted: ["NotificationCenter.default.post(name: .showUninstall, object: nil)", "await InstallerEngine().uninstall(deleteConfig: false)"],
            "Driverless menus must not offer system uninstall."
        )
    }

    func testWizardActionsConsumeOwnedRunFinalEvidence() throws {
        let path = "Sources/KeyPathInstallationWizard/UI/InstallationWizardView+Actions.swift"
        try LintScanner.assertNone(
            [#"\b(detectCurrentState|refreshSystemState)\("#, #"\bwizardStartupRevalidate\b"#], in: [path],
            planted: ["await stateMachine.detectCurrentState()", "post(name: .wizardStartupRevalidate, object: nil)"],
            "Show the result of the run. Do not look again."
        )
        let source = try String(contentsOf: LintScanner.path(path), encoding: .utf8)
        XCTAssertTrue(source.contains("applyOwnedRunResult(report)"))
        XCTAssertTrue(source.contains("report.finalContext"))
        XCTAssertTrue(source.contains("evidenceApplied"))
    }
}
