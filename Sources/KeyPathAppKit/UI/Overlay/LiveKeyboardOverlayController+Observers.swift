import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

extension LiveKeyboardOverlayController {
    // MARK: - Notification Observers

    func setupOpenOverlayWithMapperObserver() {
        Foundation.NotificationCenter.default.addObserver(
            forName: Foundation.Notification.Name.openOverlayWithMapper,
            object: nil,
            queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] (_: Foundation.Notification) in
            Task { @MainActor in
                self?.openWithMapperTab()
            }
        }

        Foundation.NotificationCenter.default.addObserver(
            forName: Foundation.Notification.Name.openOverlayWithMapperPreset,
            object: nil,
            queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] (notification: Foundation.Notification) in
            let inputKey = notification.userInfo?["inputKey"] as? String
            let outputKey = notification.userInfo?["outputKey"] as? String
            let shiftedOutputKey = notification.userInfo?["shiftedOutputKey"] as? String
            let layer = notification.userInfo?["layer"] as? String
            let appBundleId = notification.userInfo?["appBundleId"] as? String
            let appDisplayName = notification.userInfo?["appDisplayName"] as? String
            Task { @MainActor in
                self?.openWithMapperTabAndPreset(
                    inputKey: inputKey,
                    outputKey: outputKey,
                    shiftedOutputKey: shiftedOutputKey,
                    layer: layer,
                    appBundleId: appBundleId,
                    appDisplayName: appDisplayName
                )
            }
        }
    }

    @MainActor
    func openWithMapperTab() {
        for window in NSApp.windows where window.title == "KeyPath Settings" {
            window.close()
        }

        showResetCentered()
        openInspector(animated: true)

        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.1,
            execute: DispatchWorkItem {
                Foundation.NotificationCenter.default.post(
                    name: Foundation.Notification.Name.switchToMapperTab,
                    object: nil
                )
            }
        )
    }

    @MainActor
    func openWithMapperTabAndPreset(
        inputKey: String?,
        outputKey: String?,
        shiftedOutputKey: String?,
        layer: String? = nil,
        appBundleId: String?,
        appDisplayName: String?
    ) {
        for window in NSApp.windows where window.title == "KeyPath Settings" {
            window.close()
        }

        showResetCentered()
        openInspector(animated: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: DispatchWorkItem {
            var notificationUserInfo: [String: Any] = [:]
            if let inputKey, let outputKey {
                notificationUserInfo = MapperDrawerSelectionRequest.editing(
                    input: inputKey, output: outputKey, shiftedOutput: shiftedOutputKey, layer: layer.map { RuleCollectionLayer(kanataName: $0) }
                )
            }
            if let appBundleId {
                notificationUserInfo["appBundleId"] = appBundleId
            }
            if let appDisplayName {
                notificationUserInfo["appDisplayName"] = appDisplayName
            }
            Foundation.NotificationCenter.default.post(
                name: Foundation.Notification.Name.switchToMapperTab,
                object: nil,
                userInfo: notificationUserInfo.isEmpty ? nil : notificationUserInfo
            )
        })
    }

    static func resolveAccessibilityTestMode() -> Bool {
        let envVar = ProcessInfo.processInfo.environment["KEYPATH_ACCESSIBILITY_TEST_MODE"] != nil
        let prefValue = PreferencesService.shared.accessibilityTestMode
        let hasExplicitPref = UserDefaults.standard.object(forKey: "KeyPath.Testing.AccessibilityTestMode") != nil
        if hasExplicitPref {
            return prefValue
        }
        return envVar || prefValue
    }

    func observeWindowsInTheWay() {
        let observe = { [weak self] (name: Foundation.Notification.Name, action: @escaping @MainActor (LiveKeyboardOverlayController) -> Void) in
            _ = Foundation.NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: NotificationObserverManager.mainOperationQueue
            ) { [weak self] _ in
                Task { @MainActor in
                    if let self { action(self) }
                }
            }
        }
        observe(.wizardOpened) { $0.hide(for: .setup) }
        observe(.wizardClosed) { $0.restore(after: .setup) }
        observe(.updateWindowInUse) { $0.hide(for: .update) }
        observe(.updateWindowFinished) { $0.restore(after: .update) }
    }

    func hide(for other: WindowInTheWay) {
        guard let window, window.isVisible || !hiddenForWindows.isEmpty else { return }
        hiddenForWindows.insert(other)
        window.orderOut(nil)
        AppLogger.shared.log("🪟 [OverlayController] Hidden overlay for window: \(other)")
    }

    func restore(after other: WindowInTheWay) {
        guard hiddenForWindows.remove(other) != nil, hiddenForWindows.isEmpty,
              canShowOverlay(reason: "window closed: \(other)") else { return }
        window?.orderFront(nil)
        AppLogger.shared.log("🪟 [OverlayController] Restored overlay after window: \(other)")
    }

    func setupAccessibilityTestModeObserver() {
        Foundation.NotificationCenter.default.addObserver(
            forName: Foundation.Notification.Name.accessibilityTestModeChanged,
            object: nil,
            queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] (_: Foundation.Notification) in
            Task { @MainActor in
                self?.recreateWindowForTestModeChange()
            }
        }
    }

    func recreateWindowForTestModeChange() {
        let wasVisible = window?.isVisible ?? false
        let savedFrame = window?.frame

        viewModel.stopCapturing()
        dismissHintBubble()
        if uiState.isInspectorOpen || uiState.inspectorReveal > 0 {
            closeInspector(animated: false)
        }
        window?.orderOut(nil)
        window?.delegate = nil
        window = nil
        hostingView = nil

        guard wasVisible else {
            AppLogger.shared.log("🪟 [OverlayController] Test mode changed - window was hidden, will recreate on next show")
            return
        }
        guard canShowOverlay(reason: "accessibility test mode recreate") else { return }

        createWindow()
        if let savedFrame, let window {
            window.setFrame(savedFrame, display: true)
        }
        viewModel.startCapturing()
        viewModel.noteInteraction()
        window?.orderFront(nil)

        let mode = PreferencesService.shared.accessibilityTestMode ? "titled (test)" : "chromeless"
        AppLogger.shared.log("🪟 [OverlayController] Recreated overlay window as \(mode)")
    }

    func observeHealthState() {
        if healthObserver == nil {
            healthObserver = OverlayHealthIndicatorObserver(
                onStateChange: { [weak self] state in
                    self?.uiState.healthIndicatorState = state
                },
                onDismiss: { [weak self] in
                    withAnimation(.easeOut(duration: 0.3)) {
                        self?.uiState.healthIndicatorState = .dismissed
                    }
                }
            )
        }

        healthObserver?.startObserving(controller: MainAppStateController.shared)
    }

    func handleHealthIndicatorTap() {
        AppLogger.shared.log("🔘 [Controller] handleHealthIndicatorTap - bringing main window to front and opening wizard")

        NSApp.activate()

        if let mainWindow = NSApp.windows.first(where: { !$0.styleMask.contains(.borderless) && $0.level == .normal }) {
            mainWindow.makeKeyAndOrderFront(nil)
        }

        Foundation.NotificationCenter.default.post(
            name: Foundation.Notification.Name.showWizard,
            object: nil
        )

        withAnimation {
            uiState.healthIndicatorState = .dismissed
        }
    }
}
