import AppKit
import Foundation
import KeyPathCore
import KeyPathInstallationWizard
import KeyPathPermissions
import KeyPathWizardCore
import SwiftUI

// MARK: - RuntimeCoordinator + RuntimeCoordinating

extension RuntimeCoordinator: RuntimeCoordinating {
    public func currentRuntimeStatus() async -> RuntimeStatus {
        await serviceLifecycleCoordinator.currentRuntimeStatus()
    }

    public func isInTransientRuntimeStartupWindow() async -> Bool {
        await serviceLifecycleCoordinator.isInTransientRuntimeStartupWindow()
    }
}

// MARK: - PermissionRequestService + WizardPermissionRequesting

extension PermissionRequestService: WizardPermissionRequesting {}

// MARK: - InstallerServices

/// Sets the installer's services at app launch.
@MainActor
public func configureInstallerServices(runtimeCoordinator: RuntimeCoordinator) {
    let sharedValidator = SystemValidator(runtimeEvidence: { [weak runtimeCoordinator] in
        let report = runtimeCoordinator?.serviceLifecycleCoordinator.currentSessionReport()
        let running = report?.state == .running && report?.tapActive == true
        let responding = running
            ? await SystemStateProvider.shared.isEngineSocketResponding(path: report?.controlSocketPath, timeoutMs: 300)
            : false
        return (running, responding)
    })
    // Both the main app and wizard use the same capture path.
    MainAppStateController.shared.setValidator(sharedValidator)

    InstallerServices.current = InstallerServices(
        systemValidator: sharedValidator,
        runtime: runtimeCoordinator,
        makeUninstaller: {
            SessionUninstallCoordinator(prepare: {
                runtimeCoordinator.serviceLifecycleCoordinator.setPause(.uninstall, active: true)
                runtimeCoordinator.setQuitting(true)
                guard await runtimeCoordinator.serviceLifecycleCoordinator.stop(for: .uninstall) else { return false }
                runtimeCoordinator.stopConfigFileWatching()
                await runtimeCoordinator.configurationService.operationGate.suspendForUninstall()
                return true
            }, resume: {
                await runtimeCoordinator.configurationService.operationGate.resumeAfterFailedUninstall()
                runtimeCoordinator.setQuitting(false)
                runtimeCoordinator.serviceLifecycleCoordinator.setPause(.uninstall, active: false)
                runtimeCoordinator.startConfigFileWatching()
            }, removeLoginItem: {
                try await LaunchAtLoginController.shared.setEnabled(false)
            }, stopSessionWorkers: {
                let outcome = await SessionWorkerSweep.live(uninstalling: Bundle.main.bundleURL).stopAll()
                AppLogger.shared.log(
                    "[Uninstall] Session worker sweep verified=\(outcome.verified) found=\(outcome.found.map(\.pid)) remaining=\(outcome.remaining.map(\.pid))"
                )
                return outcome.result
            })
        }
    )
}

public extension WizardHost {
    /// The app's pages and services for the wizard. Wizard hosts set this in
    /// the SwiftUI environment.
    @MainActor
    static var app: WizardHost {
        WizardHost(
            makeKanataMigrationPage: { onMigrationComplete, onSkip in
                AnyView(WizardKanataMigrationPage(onMigrationComplete: onMigrationComplete, onSkip: onSkip))
            },
            makeKarabinerImportPage: { onImportComplete, onSkip in
                AnyView(WizardKarabinerImportPage(onImportComplete: onImportComplete, onSkip: onSkip))
            },
            externalKanata: ExternalKanataOperations(
                info: { try await ExternalKanataService.getExternalKanataInfo() },
                stop: { info in
                    switch await ExternalKanataService.stopExternalKanata(info) {
                    case .success, .processNotFound:
                        .success(())
                    case let .killFailed(reason):
                        .failure(NSError(domain: "ExternalKanata", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]))
                    case let .launchAgentDisableFailed(reason):
                        .failure(NSError(domain: "ExternalKanata", code: 2, userInfo: [NSLocalizedDescriptionKey: reason]))
                    }
                },
                isRunning: { await ExternalKanataService.hasExternalKanataRunning() }
            ),
            permissionRequests: PermissionRequestService.shared,
            restartKeyPath: {
                let relaunch = Process()
                relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
                // Reopen this copy only after normal termination drains the keyboard worker.
                relaunch.arguments = ["-c", """
                i=0
                while kill -0 "$1" 2>/dev/null; do
                    [ "$i" -lt 300 ] || exit 1
                    i=$((i + 1))
                    /bin/sleep 0.2
                done
                exec /usr/bin/open "$2"
                """, "keypath-restart", String(getpid()), Bundle.main.bundlePath]
                do {
                    try relaunch.run()
                } catch {
                    AppLogger.shared.error("Could not schedule KeyPath restart: \(error)")
                    return false
                }
                NSApplication.shared.terminate(nil)
                return true
            }
        )
    }
}
