import AppKit
import KeyPathCore
import KeyPathPermissions
import KeyPathWizardCore
import SwiftUI

/// Accessibility permission page - dedicated page for Accessibility permissions
public struct WizardAccessibilityPage: View {
    @Environment(\.wizardHost) private var wizardHost
    public let onRefresh: () async -> Void
    public let onNavigateToPage: ((WizardPage) -> Void)?
    public let onDismiss: (() -> Void)?
    public let kanataManager: any RuntimeCoordinating
    @State private var permissionSnapshot: PermissionOracle.Snapshot?
    @State private var restartFailed = false
    /// When the automatic Accessibility prompt for KeyPath.app was last triggered.
    /// Drives escalation to the drag-to-authorize helper if the grant never
    /// registers (#933).
    @State private var keyPathRequestAttemptedAt: Date?

    @Environment(WizardStateMachine.self) private var stateMachine

    private var systemState: WizardSystemState {
        stateMachine.wizardState
    }

    private var allIssues: [WizardIssue] {
        stateMachine.wizardIssues
    }

    public init(
        onRefresh: @escaping () async -> Void,
        onNavigateToPage: ((WizardPage) -> Void)?,
        onDismiss: (() -> Void)?,
        kanataManager: any RuntimeCoordinating
    ) {
        self.onRefresh = onRefresh
        self.onNavigateToPage = onNavigateToPage
        self.onDismiss = onDismiss
        self.kanataManager = kanataManager
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                VStack(spacing: 24) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 88, weight: .light))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                        .padding(.bottom, 8)

                    if let guidance = runtimeRelaunchGuidance {
                        Text("Restart KeyPath to re-enable remapping")
                            .font(.largeTitle.weight(.semibold))
                            .multilineTextAlignment(.center)
                        if let restart = wizardHost.restartKeyPath, !restartFailed {
                            Button("Restart KeyPath") {
                                restartFailed = !restart()
                            }
                            .buttonStyle(WizardDesign.Component.PrimaryButton())
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("wizard_accessibility_restart_keypath")
                        } else {
                            Text(guidance)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 560)
                                .accessibilityIdentifier("wizard_accessibility_relaunch_guidance")
                        }
                    } else if let snapshot = permissionSnapshot, !snapshot.accessibility.isReady {
                        Text(AccessibilityPermissionPresentation.current.enableTitle)
                            .font(.largeTitle.weight(.semibold))
                            .multilineTextAlignment(.center)

                        Text("Let KeyPath apply your remaps and keyboard shortcuts.")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 560)

                        Button("Open System Settings") {
                            openAccessibilityPermissionGrant()
                        }
                        .buttonStyle(WizardDesign.Component.PrimaryButton())
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("wizard-accessibility-keypath-turn-on")

                        Text(AccessibilityPermissionPresentation.current.turnOnInstruction)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)

                        if !isRunningFromApplicationsFolder {
                            Text("Move KeyPath to Applications and reopen it before enabling access.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }

                        // No KeyPath row after the request: offer the manual add (#933).
                        if keyPathAccessibilityGuidance == .manualFallback {
                            AccessibilityManualFallbackCard()
                                .frame(maxWidth: 560)
                        }
                    } else if permissionSnapshot != nil {
                        Label(AccessibilityPermissionPresentation.current.enabledTitle, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("wizard_accessibility_enabled")
                    } else {
                        ProgressView("Checking current permissions…")
                    }
                }
                .padding(.horizontal, 40)
                .heroSectionContainer()
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .background(WizardDesign.Colors.wizardBackground)
            .wizardDetailPage()
        }
        .task { @MainActor in
            while !Task.isCancelled {
                let snapshot = await SystemStateProvider.shared.refreshPermissionSnapshot()
                guard !Task.isCancelled else { return }
                permissionSnapshot = snapshot

                if snapshot.accessibility.isReady, !snapshot.runtimeKeyAccess.status.isBlocking {
                    await onRefresh()
                    guard !Task.isCancelled, stateMachine.currentPage == .accessibility else { return }
                    await navigateToNextStep()
                    return
                }

                guard await WizardSleep.ms(1000) else { return }
            }
        }
        .onDisappear {
            DragToAuthorizeController.shared.dismiss(animated: false)
        }
    }

    // MARK: - Computed Properties

    private var isRunningFromApplicationsFolder: Bool {
        let appPath = Bundle.main.bundleURL.standardizedFileURL.path
        let userApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true).standardizedFileURL.path
        return appPath.hasPrefix("/Applications/") || appPath.hasPrefix(userApplications + "/")
    }

    private var runtimeRelaunchGuidance: String? {
        guard let snapshot = permissionSnapshot, snapshot.accessibility.isReady,
              snapshot.runtimeKeyAccess.status.isBlocking else { return nil }
        return snapshot.blockingIssue
    }

    /// Escalation state for KeyPath.app's own Accessibility grant. Uses the shared
    /// permission-agnostic `AutomaticPromptGuidance` resolver: once the automatic-prompt
    /// wait window elapses without a grant, the drag-to-authorize fallback appears
    /// instead of stranding the user at "Turn On" (#933).
    private var keyPathAccessibilityGuidance: AutomaticPromptGuidance {
        resolveAutomaticPromptGuidance(
            AutomaticPromptGuidanceInput(
                keyPathReady: permissionSnapshot?.accessibility.isReady ?? false,
                requestAttempted: keyPathRequestAttemptedAt != nil,
                secondsSinceRequest: keyPathRequestAttemptedAt.map { Date().timeIntervalSince($0) }
            )
        )
    }

    // MARK: - Actions

    private func openAccessibilityPermissionGrant() {
        AppLogger.shared.log("🔐 [WizardAccessibilityPage] Accessibility permission flow starting")

        // Ask macOS first (this adds KeyPath's row), and record the attempt so the
        // manual card appears if the grant never registers.
        if keyPathRequestAttemptedAt == nil { keyPathRequestAttemptedAt = Date() }
        let permissionRequests = wizardHost.permissionRequests
        Task { @MainActor in
            if let service = permissionRequests {
                // Keep the service's cooldown: macOS shows its dialog on every
                // request, so a user pressing this button again while the grant
                // has not taken effect would get the same dialog each time.
                // Later presses only open Settings.
                _ = await service.requestAccessibilityPermission(ignoreCooldown: false)
            }
            openAccessibilitySettings()
        }
    }

    private func openAccessibilitySettings() {
        AppLogger.shared.log(
            "🔐 [WizardAccessibilityPage] Opening Accessibility settings manually"
        )

        // Fallback: Open System Settings > Privacy & Security > Accessibility
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) {
            let ok = NSWorkspace.shared.open(url)
            if ok {
                WizardWindowManager.shared.markSystemSettingsOpened()
            } else {
                // Fallback: open System Settings app if deep-link fails
                if NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app")) {
                    WizardWindowManager.shared.markSystemSettingsOpened()
                }
            }
        }
    }

    private func navigateToNextStep() async {
        // Accessibility is the only permission, so System Settings is no longer needed.
        WizardWindowManager.shared.performFullCleanup()
        let nextPage = await stateMachine.getNextPage(for: systemState, issues: allIssues)
        guard !Task.isCancelled, stateMachine.currentPage == .accessibility else { return }
        stateMachine.navigateToPage(nextPage ?? .summary)
    }
}

// MARK: - Manual fallback guidance (#933)

/// Shown when the automatic Accessibility prompt for KeyPath.app never registers a
/// grant. Offers the drag-to-authorize helper — opens System Settings and floats a
/// tile the user drags KeyPath into — instead of leaving them at a "Turn On" button
/// that appeared to do nothing.
private struct AccessibilityManualFallbackCard: View {
    @Environment(\.wizardHost) private var wizardHost
    @State private var resetMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Didn't see a permission prompt?", systemImage: "hand.raised.circle")
                .font(.headline)

            Text(
                "On some macOS versions the automatic prompt doesn't appear. You can add KeyPath to \(AccessibilityPermissionPresentation.current.name) yourself:"
            )
            .font(.callout)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            // A switch that is already on can belong to another copy of KeyPath (a
            // development build, an old copy in the Trash). macOS ties the grant to
            // that copy's signature, so this one still reads as denied. Only
            // removing the row and adding it again replaces the signature.
            Text(
                "If KeyPath is already switched on there, select it, remove it with −, then add it again. The switch can belong to another copy of KeyPath."
            )
            .font(.callout)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Button("Add KeyPath to \(AccessibilityPermissionPresentation.current.name)") {
                DragToAuthorizeController.shared.present(for: .accessibility, subject: .keyPath)
            }
            .buttonStyle(WizardDesign.Component.SecondaryButton())
            .accessibilityIdentifier("wizard_accessibility_manual_fallback")
            .padding(.top, 4)

            // Re-adding with + keeps the old row's signature, so offer to delete
            // KeyPath's own row and ask macOS again for this build.
            Button("Reset KeyPath's Permission") {
                resetKeyPathRow()
            }
            .buttonStyle(WizardDesign.Component.SecondaryButton())
            .accessibilityIdentifier("wizard_accessibility_reset_row")

            if let resetMessage {
                Text(resetMessage)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(WizardDesign.Spacing.cardPadding)
        .background(
            WizardDesign.Colors.warning.opacity(0.06),
            in: RoundedRectangle(cornerRadius: WizardDesign.Layout.cornerRadius)
        )
    }

    private func resetKeyPathRow() {
        AppLogger.shared.log("🔐 [WizardAccessibilityPage] Resetting KeyPath's own Accessibility row")
        guard PermissionRowReset.reset(.accessibility) else {
            resetMessage = String(localized: "macOS did not reset KeyPath's entry. Remove KeyPath with − in System Settings, then add it again.")
            return
        }
        resetMessage = String(localized: "Reset. Allow KeyPath when macOS asks, then turn it on in System Settings.")
        let permissionRequests = wizardHost.permissionRequests
        Task { @MainActor in
            if let service = permissionRequests {
                // The row is gone, so this asks for a fresh row bound to this build.
                _ = await service.requestAccessibilityPermission(ignoreCooldown: true)
            }
        }
    }
}
