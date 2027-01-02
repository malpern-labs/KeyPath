import KeyPathCore
import KeyPathInstallationWizard
import KeyPathPermissions
import KeyPathWizardCore
import SwiftUI

// MARK: - Status Detail Evaluation

extension StatusSettingsTabView {
    enum OverallHealthLevel: Int {
        case success = 0
        case warning = 1
        case critical = 2
        case checking = 3
        case disabled = 4

        var accessibilityValue: String {
            switch self {
            case .success: String(localized: "success", comment: "VoiceOver status value")
            case .warning: String(localized: "warning", comment: "VoiceOver status value")
            case .critical: String(localized: "critical", comment: "VoiceOver status value")
            case .checking: String(localized: "checking", comment: "VoiceOver status value")
            case .disabled: String(localized: "disabled", comment: "VoiceOver status value")
            }
        }
    }

    /// Everything else is healthy and only Caps Lock rules are paused. The
    /// setup wizard knows nothing about Caps Lock, so "Fix it" must open
    /// the same keyboard options as Caps Lock Remap.
    var capsPausedIsOnlyIssue: Bool {
        Self.capsPausedIsOnlyIssue(
            capsPaused: kanataManager.capsPausedMessage != nil,
            runtimeHealthy: systemContext.map { $0.services.kanataRunning && $0.services.isHealthy } ?? false,
            permissionsReady: permissionSnapshot?.isSystemReady ?? false,
            wizardSeverities: wizardIssues.map(\.severity)
        )
    }

    /// Any wizard issue above `info` sends Fix it to the wizard instead.
    static func capsPausedIsOnlyIssue(
        capsPaused: Bool, runtimeHealthy: Bool,
        permissionsReady: Bool, wizardSeverities: [WizardIssue.IssueSeverity]
    ) -> Bool {
        capsPaused && runtimeHealthy && permissionsReady
            && !wizardSeverities.contains { $0 != .info }
    }

    var overallHealthLevel: OverallHealthLevel {
        // The user deliberately switched the service off. This is a calm,
        // intentional state — not a fault — so it takes precedence over both the
        // loading guard and the health checks below (which all assume the
        // service should be running). Checked before the guard so the icon/tint
        // stay in sync with systemHealthMessage's "KeyPath is Off".
        if isIntentionallyDisabled {
            return .disabled
        }
        // Also calm: nothing is wrong, and nothing here can end it.
        if kanataManager.isPausedByMacOS { return .disabled }

        guard let context = systemContext, permissionSnapshot != nil else { return .checking }
        if kanataManager.isStarting(checkedAt: context.timestamp), !context.services.kanataRunning { return .checking }

        let hasBlockingIssues = wizardIssues.contains { $0.severity == .critical || $0.severity == .error }
        if hasBlockingIssues {
            return .critical
        }

        // Extra app copies are housekeeping advice, not runtime health evidence.

        if !context.services.isHealthy || !(permissionSnapshot?.isSystemReady ?? false) {
            return .warning
        }

        if kanataManager.capsPausedMessage != nil {
            return .warning
        }

        return .success
    }

    var systemHealthIcon: String {
        switch overallHealthLevel {
        case .success:
            "checkmark.circle.fill"
        case .warning:
            "exclamationmark.triangle.fill"
        case .critical:
            "xmark.circle.fill"
        case .checking:
            "gear"
        case .disabled:
            isIntentionallyDisabled ? "power.circle.fill" : "pause.circle.fill"
        }
    }

    var systemHealthTint: Color {
        switch overallHealthLevel {
        case .success:
            .green
        case .warning:
            .orange
        case .critical:
            .red
        case .checking:
            .secondary
        case .disabled:
            .secondary
        }
    }

    var systemHealthMessage: String {
        if isIntentionallyDisabled {
            return String(localized: "KeyPath is Off")
        }
        if kanataManager.isPausedByMacOS { return String(localized: "Paused by macOS") }
        guard let context = systemContext else { return String(localized: "Checking status…") }
        if !context.services.kanataRunning {
            if kanataManager.isStarting(checkedAt: context.timestamp) { return String(localized: "Starting…") }
            if startIsRefused { return String(localized: "Remapping Can’t Start") }
            return kanataServiceStatus
        }
        if !(permissionSnapshot?.isSystemReady ?? false) {
            // Distinguish "not verified" (no FDA) from actual missing permissions
            if let snapshot = permissionSnapshot {
                let evaluation = permissionGaps(in: snapshot)
                if evaluation.missingOrDenied.isEmpty, !evaluation.unknown.isEmpty {
                    return String(localized: "Permissions Unverified")
                }
            }
            return String(localized: "Permissions Required")
        }
        if kanataManager.capsPausedMessage != nil {
            return String(localized: "Caps Lock Needs Attention")
        }
        return overallHealthLevel == .success ? String(localized: "Everything's Working") : String(localized: "Setup Needed")
    }

    var kanataServiceStatus: String {
        guard let context = systemContext else { return String(localized: "Checking…") }
        return context.services.kanataRunning ? String(localized: "Service Running") : String(localized: "Service Stopped")
    }

    var primaryIssueDetail: StatusDetail? {
        statusDetails
            .sorted { $0.level.rawValue > $1.level.rawValue }
            .first(where: { $0.level.isIssue })
    }

    var statusDetails: [StatusDetail] {
        var details: [StatusDetail] = [serviceStatusDetail]

        if let detail = permissionDetail {
            details.append(detail)
        }

        if let detail = kanataLogsDetail {
            details.append(detail)
        }

        return details
    }

    /// A stopped runtime says why when it knows, instead of only how to start it.
    /// A refusal comes first and stands alone: the switch can't get past it.
    static func stoppedMessage(refusal: String? = nil, lastError: String?) -> String {
        if let refusal { return refusal }
        guard let lastError, !lastError.isEmpty else { return String(localized: "Remapping is stopped. Use the switch above to turn it on.") }
        // A reason that already says remapping stopped stands alone; a prefix repeated it
        // ("Runtime is stopped. Remapping stopped…"). Other reasons (a refused configuration,
        // a Caps Lock setup error) do not say so, and keep the lead-in.
        if lastError.localizedCaseInsensitiveContains(String(localized: "Remapping stopped")) { return lastError }
        return String(localized: "Remapping is stopped. \(lastError)")
    }

    var serviceStatusDetail: StatusDetail {
        guard let context = systemContext else {
            return StatusDetail(
                title: String(localized: "Keyboard remapping"),
                message: String(localized: "Checking current status…"),
                icon: "ellipsis.circle",
                level: .info
            )
        }

        if isIntentionallyDisabled {
            return StatusDetail(
                title: String(localized: "Keyboard remapping"),
                message: String(localized: "Turned off. Flip the switch above to resume remapping."),
                icon: "power",
                level: .info
            )
        }

        if kanataManager.isPausedByMacOS {
            return StatusDetail(
                title: String(localized: "Keyboard remapping"),
                message: String(localized: "macOS is protecting a password or other secure typing. Your original keys work, and remapping comes back by itself."),
                icon: "pause.circle",
                level: .info
            )
        }

        if context.services.kanataRunning {
            // KeyPath has one runtime (ADR-047), so its internal name is not shown here.
            let runtimeMessage = String(localized: "Running normally.")
            if let paused = kanataManager.capsPausedMessage {
                return StatusDetail(
                    title: String(localized: "Keyboard remapping"),
                    // The paused message stands alone: "Running normally." before it read as a contradiction.
                    message: paused,
                    icon: "capslock",
                    level: .warning
                )
            }
            return StatusDetail(
                title: String(localized: "Keyboard remapping"),
                message: String(localized: "\(runtimeMessage) Powered by Kanata."),
                icon: "bolt.fill",
                level: .success
            )
        }

        if kanataManager.isStarting(checkedAt: context.timestamp) {
            return StatusDetail(
                title: String(localized: "Keyboard remapping"),
                message: String(localized: "Starting…"),
                icon: "ellipsis.circle",
                level: .info
            )
        }

        return StatusDetail(
            title: String(localized: "Keyboard remapping"),
            message: Self.stoppedMessage(
                refusal: MainAppStateController.shared.serviceLifecycle?.knownStartRefusal, lastError: kanataManager.lastError
            ),
            icon: "pause.circle",
            level: .warning,
            actions: [
                StatusDetailAction(
                    title: String(localized: "Open System Settings"),
                    icon: "list.bullet",
                    identifier: "status-action-open-system-settings"
                ) {
                    SystemDiagnostics.open(.systemSettings)
                },
                StatusDetailAction(
                    title: String(localized: "Open Wizard"),
                    icon: "wand.and.stars",
                    identifier: "status-action-open-wizard"
                ) {
                    openRepairWizard(at: .summary)
                }
            ]
        )
    }

    var permissionDetail: StatusDetail? {
        guard let snapshot = permissionSnapshot else {
            return StatusDetail(
                title: String(localized: "Permissions"),
                message: String(localized: "Checking current permissions…"),
                icon: "ellipsis.circle",
                level: .info
            )
        }

        let evaluation = permissionGaps(in: snapshot)

        if evaluation.missingOrDenied.isEmpty, evaluation.unknown.isEmpty {
            return StatusDetail(
                title: String(localized: "Permissions"),
                message: String(localized: "All required permissions are granted."),
                icon: "checkmark.shield.fill",
                level: .success
            )
        }

        var lines: [String] = []
        if let blocking = snapshot.blockingIssue {
            lines.append(blocking)
        }
        if !evaluation.missingOrDenied.isEmpty {
            lines.append(String(localized: "Missing: \(evaluation.missingOrDenied.joined(separator: ", "))"))
        }
        if !evaluation.unknown.isEmpty {
            lines.append(String(localized: "Not yet verified: \(evaluation.unknown.joined(separator: ", ")). Retry setup to check current access."))
        }

        var actions: [StatusDetailAction] = []

        if !evaluation.unknown.isEmpty {
            actions.append(
                StatusDetailAction(
                    title: String(localized: "Retry Setup"),
                    icon: "wand.and.stars",
                    identifier: "status-action-retry-setup"
                ) {
                    openRepairWizard(at: .summary)
                }
            )
        }

        if evaluation.hasErrors || !evaluation.missingOrDenied.isEmpty {
            actions.append(
                StatusDetailAction(
                    title: String(localized: "Fix", comment: "Status action button: fix missing permissions"),
                    icon: "wand.and.stars",
                    identifier: "status-action-fix"
                ) {
                    showingPermissionAlert = true
                }
            )
        }

        if !snapshot.accessibility.isReady {
            actions.append(
                StatusDetailAction(
                    title: AccessibilityPermissionPresentation.current.openButtonTitle,
                    icon: "figure.walk",
                    identifier: "status-action-open-accessibility",
                    accessibilityTitle: AccessibilityPermissionPresentation.current.openTitle
                ) {
                    SystemDiagnostics.open(.accessibility)
                }
            )
        }

        return StatusDetail(
            title: String(localized: "Permissions"),
            message: lines.joined(separator: "\n"),
            icon: "exclamationmark.shield",
            level: evaluation.hasErrors ? .critical : .warning,
            actions: actions
        )
    }

    var kanataLogsDetail: StatusDetail? {
        // Show logs affordance when service isn't healthy or has daemon issues.
        // Not when the user simply turned the service off — there's nothing to
        // troubleshoot.
        guard !isIntentionallyDisabled else { return nil }
        guard serviceStatusDetail.level != .success else { return nil }
        return StatusDetail(
            title: String(localized: "KeyPath Logs"),
            message: String(localized: "Open KeyPath’s log for remapping startup errors and permission failures."),
            icon: "doc.text.magnifyingglass",
            level: .info,
            actions: [
                StatusDetailAction(
                    title: String(localized: "Open", comment: "Status action button: open the log file"),
                    icon: "doc.text",
                    identifier: "status-action-open"
                ) {
                    openFileInPreferredEditor(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/KeyPath/keypath-debug.log"))
                }
            ]
        )
    }

    func permissionGaps(in snapshot: PermissionOracle.Snapshot) -> (
        missingOrDenied: [String],
        unknown: [String],
        hasErrors: Bool
    ) {
        var missingOrDenied: [String] = []
        var unknown: [String] = []
        var hasErrors = false

        func append(status: PermissionOracle.Status, label: String) {
            guard !status.isReady else { return }
            switch status {
            case .unknown:
                unknown.append(label)
            case .denied:
                missingOrDenied.append(label)
            case .error:
                missingOrDenied.append(label)
                hasErrors = true
            case .granted:
                break
            }
        }

        append(status: snapshot.accessibility, label: String(localized: "KeyPath \(AccessibilityPermissionPresentation.current.name)"))
        // The runtime's own report: it uses KeyPath's grant, so a gap here means it needs relaunching.
        append(status: snapshot.runtimeKeyAccess.status, label: String(localized: "Runtime key access"))

        return (missingOrDenied, unknown, hasErrors)
    }
}
