import Foundation
@testable import KeyPathAppKit
@testable import KeyPathCore
import Testing

// MARK: - Auto-Fix Logic

@Suite("RecoveryCoordinator — Auto-Fix Logic")
@MainActor
struct RecoveryCoordinatorAutoFixTests {
    @Test("canAutoFix returns diagnostic.canAutoFix")
    func canAutoFixReturnsDiagnosticValue() {
        let coordinator = RecoveryCoordinator()

        let fixable = makeDiagnostic(canAutoFix: true)
        #expect(coordinator.canAutoFix(fixable) == true)

        let notFixable = makeDiagnostic(canAutoFix: false)
        #expect(coordinator.canAutoFix(notFixable) == false)
    }

    @Test("autoFixActionType returns resetConfig for configuration category")
    func autoFixReturnsResetConfigForConfiguration() {
        let coordinator = RecoveryCoordinator()
        let diagnostic = makeDiagnostic(category: .configuration, canAutoFix: true)

        let actionType = coordinator.autoFixActionType(diagnostic)
        #expect(actionType == .resetConfig)
    }

    /// The daemon exit diagnosis that produced "Process Terminated" is gone;
    /// process diagnostics no longer map to an automatic restart.
    @Test("autoFixActionType returns nil for process diagnostics")
    func autoFixReturnsNilForProcessDiagnostics() {
        let coordinator = RecoveryCoordinator()
        let diagnostic = makeDiagnostic(
            category: .process,
            title: "Process Terminated",
            canAutoFix: true
        )

        let actionType = coordinator.autoFixActionType(diagnostic)
        #expect(actionType == nil)
    }

    @Test("autoFixActionType returns nil when canAutoFix is false")
    func autoFixReturnsNilWhenNotFixable() {
        let coordinator = RecoveryCoordinator()
        let diagnostic = makeDiagnostic(category: .configuration, canAutoFix: false)

        let actionType = coordinator.autoFixActionType(diagnostic)
        #expect(actionType == nil)
    }

    @Test("autoFixActionType returns nil for unrecognized categories")
    func autoFixReturnsNilForUnrecognizedCategories() {
        let coordinator = RecoveryCoordinator()
        let diagnostic = makeDiagnostic(category: .conflict, canAutoFix: true)

        let actionType = coordinator.autoFixActionType(diagnostic)
        #expect(actionType == nil)
    }
}

// MARK: - Test Helpers

private func makeDiagnostic(
    severity: DiagnosticSeverity = .error,
    category: DiagnosticCategory = .process,
    title: String = "Test Diagnostic",
    canAutoFix: Bool = false
) -> KanataDiagnostic {
    KanataDiagnostic(
        timestamp: Date(),
        severity: severity,
        category: category,
        title: title,
        description: "Test description",
        technicalDetails: "Test details",
        suggestedAction: "Test action",
        canAutoFix: canAutoFix
    )
}
