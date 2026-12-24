import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

// MARK: - Window Management, Launcher KeyMap & Cheat Sheet

extension ContextHUDController {
    var isSuppressedForApp: Bool {
        OverlayAppSuppressor.shouldSuppress(
            frontBundle: frontmostBundleID(),
            userSuppressed: preferences.overlaySuppressedBundleIDs
        )
    }

    func suppressForApp() {
        if cheatSheetVisible {
            dismissCheatSheet()
        } else {
            dismiss()
        }
    }

    /// One non-activating window and hosting tree for the whole session.
    /// A new frame supersedes an in-flight fade without resetting selection.
    func showWindow() {
        guard !isSuppressedForApp else { suppressForApp(); return }
        if window == nil { createWindow() }
        guard let window else { return }
        presentationGeneration &+= 1
        let entering = !window.isVisible
        let interrupting = isDismissing
        isDismissing = false
        positionWindow()
        guard entering || interrupting else { return }
        if entering {
            window.alphaValue = 0
            window.orderFront(nil)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.085
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
    }

    func dismiss() {
        sequenceHintTask?.cancel()
        sequenceHintTask = nil
        sequenceHints = SequenceHintTimeline()
        layerMapTask?.cancel()
        layerMapTask = nil
        fadeOut()
    }

    func fadeOut(timedOut: Bool = false) {
        presentationGeneration &+= 1
        let generation = presentationGeneration
        guard let window, window.isVisible else {
            viewModel.sequenceHint = nil
            return
        }
        // Retain the outgoing rows through the fade. Clearing them here
        // briefly exposes the preceding page or the last active layer.
        isDismissing = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : (timedOut ? 0.160 : 0.074)
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, presentationGeneration == generation else { return }
                self.window?.orderOut(nil)
                isDismissing = false
                viewModel.sequenceHint = nil
            }
        }
    }

    // MARK: - Launcher KeyMap from Collections

    func buildLauncherKeyMap(from collections: [RuleCollection]) -> [UInt16: LayerKeyInfo] {
        guard let launcherCollection = collections.first(where: { $0.id == RuleCollectionIdentifier.launcher }),
              let config = launcherCollection.configuration.launcherGridConfig
        else {
            return [:]
        }

        var keyMap: [UInt16: LayerKeyInfo] = [:]
        let collectionId = launcherCollection.id

        for mapping in config.mappings where mapping.isEnabled {
            guard let keyCode = KeyboardVisualizationViewModel.kanataNameToKeyCode(mapping.key) else {
                continue
            }

            let info: LayerKeyInfo = switch mapping.action {
            case let .launchApp(name, bundleId):
                .appLaunch(appIdentifier: bundleId ?? name, collectionId: collectionId)
            case let .openURL(urlString):
                .webURL(url: urlString, collectionId: collectionId)
            case .openFolder, .runScript:
                .pushMsg(message: mapping.action.displayName, collectionId: collectionId)
            default:
                .pushMsg(message: mapping.action.displayName, collectionId: collectionId)
            }

            keyMap[keyCode] = info
        }

        return keyMap
    }

    func preloadLauncherIcons(keyMap: [UInt16: LayerKeyInfo]) async {
        await withTaskGroup(of: Void.self) { group in
            for (_, info) in keyMap {
                if let appId = info.appLaunchIdentifier {
                    _ = IconResolverService.shared.resolveAppIcon(for: appId)
                }
                if let url = info.urlIdentifier {
                    group.addTask {
                        await IconResolverService.shared.preloadIcon(for: .url(url))
                    }
                }
            }
        }
    }

    // MARK: - Window Creation & Positioning

    func createWindow() {
        let hudView = ContextHUDView(viewModel: viewModel)
        let hosting = NSHostingView(rootView: hudView)
        hosting.sizingOptions = [.intrinsicContentSize]

        let newWindow = ContextHUDWindow(contentView: hosting)
        hostingView = hosting
        window = newWindow
    }

    func positionWindow() {
        guard let window, let screen = NSScreen.main else { return }

        let screenFrame = screen.visibleFrame

        if let hostingView {
            hostingView.invalidateIntrinsicContentSize()
            hostingView.layoutSubtreeIfNeeded()

            let fittingSize = hostingView.fittingSize
            let horizontalMargin: CGFloat = 64
            let verticalMargin: CGFloat = 80
            let maxWidth = max(237, screenFrame.width - horizontalMargin)
            let maxHeight = max(400, screenFrame.height - verticalMargin)
            let width = min(ceil(fittingSize.width), maxWidth)
            let height = min(ceil(fittingSize.height), maxHeight)
            let frame = NSRect(
                x: (screenFrame.midX - width / 2).rounded(),
                y: (screenFrame.midY - height / 2).rounded(),
                width: width, height: height
            )
            if frame != window.frame { window.setFrame(frame, display: true) }
        }
    }

    // MARK: - Backtick Cheat Sheet

    func startBacktickMonitor() {
        backtickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                self?.handleBacktickCandidate(event)
            }
        }
    }

    func handleBacktickCandidate(_ event: NSEvent) {
        guard !cheatSheetVisible,
              kindaVimPackInstalled,
              event.charactersIgnoringModifiers == "`",
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
              KindaVimStateAdapter.shared.state.mode == .normal
        else { return }

        showKindaVimCheatSheet()
    }

    func showKindaVimCheatSheet() {
        guard !isSuppressedForApp, !sequenceHints.isActive else { return }
        stopLayerHints()
        cheatSheetVisible = true

        if !hasStartedKindaVimStateMonitoring {
            kindaVimStateAdapter.startMonitoring()
            hasStartedKindaVimStateMonitoring = true
        }

        viewModel.update(
            layerName: "nav",
            keyMap: [:],
            collections: [],
            style: .kindaVimLearning,
            holdLabels: [:],
            kindaVimState: kindaVimStateAdapter.state,
            kindaVimLeaderHUDMode: .cheatSheetOnly
        )

        showWindow()
        installCheatSheetDismissMonitors()
    }

    func installCheatSheetDismissMonitors() {
        cheatSheetDismissKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            Task { @MainActor in
                self?.dismissCheatSheet()
            }
        }
        cheatSheetDismissClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.dismissCheatSheet()
            }
        }
    }

    func dismissCheatSheet() {
        guard cheatSheetVisible else { return }
        cheatSheetVisible = false

        if let m = cheatSheetDismissKeyMonitor { NSEvent.removeMonitor(m) }
        if let m = cheatSheetDismissClickMonitor { NSEvent.removeMonitor(m) }
        cheatSheetDismissKeyMonitor = nil
        cheatSheetDismissClickMonitor = nil

        dismiss()
    }
}
