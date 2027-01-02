import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore

/// The time the launcher's layer is on, from opening it to letting go. It may show the keyboard
/// and bring KeyPath forward, and it puts both back once: after a choice, or when someone only looked.
struct LauncherSession {
    enum End { case chose, left }

    /// Letting go returns here, or to the base layer. A layer opened from the launcher is still part of it.
    let openedFrom: String
    var keyboardWasHidden: Bool
    var appWasHidden: Bool
    /// Goes back to the app that was in front. Nil if KeyPath was, or did not come forward.
    let returnToOtherApp: (@MainActor () -> Void)?
    /// How many times KeyPath had switched layers by itself when this began.
    let layerSwitches: Int
    /// A KeyPath window, or something macOS shows over every app, has the front and keeps it.
    var frontIsTaken = false
    /// Everything is back as it was, though the layer may still be held.
    var isOver = false
}

/// An app that is asked to come forward does so a moment later. Until then KeyPath still has the front,
/// and a question asked in that moment would have no app to go back to.
struct ComingForward<App: Equatable> {
    private var asked: (app: App, until: ContinuousClock.Instant)?

    mutating func ask(_ app: App, now: ContinuousClock.Instant = .now) {
        asked = (app, now + .seconds(1))
    }

    /// The other app in front, or about to be. Nil if that is KeyPath.
    func other(frontmost: App?, own: App, now: ContinuousClock.Instant = .now) -> App? {
        if let frontmost, frontmost != own { return frontmost }
        guard let asked, now < asked.until else { return nil }
        return asked.app
    }
}

/// What the launcher needs to know of KeyPath among the other apps, and may change.
@MainActor
struct AppPresence {
    var isHidden: () -> Bool
    var isInFront: () -> Bool
    var hide: () -> Void
    var comeForward: () -> Void
    var returnToOtherApp: () -> (@MainActor () -> Void)?

    private static var comingForward = ComingForward<NSRunningApplication>()

    static let live = AppPresence(
        isHidden: { NSApp.isHidden },
        isInFront: { NSApp.isActive },
        hide: { NSApp.hide(nil) },
        comeForward: {
            if NSApp.isHidden { NSApp.unhide(nil) }
            NSApp.activate()
        },
        returnToOtherApp: {
            guard let app = comingForward.other(frontmost: NSWorkspace.shared.frontmostApplication, own: .current) else { return nil }
            return {
                comingForward.ask(app)
                NSApp.yieldActivation(to: app)
                app.activate(from: .current)
            }
        }
    )
}

extension LiveKeyboardOverlayController {
    // MARK: - Launcher Session

    func handleLauncherLayerTransition(normalizedLayer: String) {
        if normalizedLayer == "launcher" {
            handleLauncherLayerActivated()
        } else if normalizedLayer == "base" || normalizedLayer == launcherSession?.openedFrom || hasSwitchedLayerSinceLauncher {
            endLauncherSession(.left)
            launcherSession = nil
        }
    }

    /// KeyPath switched to another layer and stays there. A layer that is only held is still the launcher's.
    private var hasSwitchedLayerSinceLauncher: Bool {
        guard let session = launcherSession, let manager = ruleCollectionsManager else { return false }
        return manager.isOnSwitchedLayer && manager.layerSwitches != session.layerSwitches
    }

    func handleLauncherLayerActivated() {
        guard launcherSession == nil, canShowOverlay(reason: "launcher activation") else { return }
        let appWasHidden = appPresence.isHidden()
        let keyboardWasHidden = !isVisible
        let comesForward = appWasHidden || keyboardWasHidden
        launcherSession = LauncherSession(
            openedFrom: viewModel.liveLayerName.lowercased(),
            keyboardWasHidden: keyboardWasHidden,
            appWasHidden: appWasHidden,
            returnToOtherApp: comesForward ? appPresence.returnToOtherApp() : nil,
            layerSwitches: ruleCollectionsManager?.layerSwitches ?? 0
        )
        guard comesForward else { return }

        AppLogger.shared.log(
            "🪟 [OverlayController] Launcher activated while hidden (app=\(appWasHidden), overlay=\(keyboardWasHidden)) - bringing to front"
        )
        appPresence.comeForward()
        showForQuickLaunch(bypassHiddenCheck: true)
    }

    /// The layer's own message can come before this, and then everything is already back.
    /// A script opens nothing by itself, so the app that was in front gets it back.
    func noteLauncherActionDispatched(opensSomething: Bool = true) {
        endLauncherSession(opensSomething ? .chose : .left)
    }

    /// Brings a question forward. Call what it returns once it is answered: that puts everything back,
    /// unless another app or KeyPath window has come forward since.
    func comeForwardForQuestion() -> @MainActor () -> Void {
        // A launcher that is over, or that opened a window, says nothing about what is in front now.
        let launcher = launcherSession.flatMap { $0.isOver || $0.frontIsTaken ? nil : $0 }
        let wasHidden = launcher?.appWasHidden ?? appPresence.isHidden()
        let back = wasHidden ? appPresence.hide : launcher?.returnToOtherApp ?? appPresence.returnToOtherApp()
        comeForwardForWindow()
        let windows = windowsBroughtForward
        return { [weak self] in
            guard let self, windowsBroughtForward == windows, appPresence.isInFront() else { return }
            back?()
        }
    }

    /// Letting go then hides only the keyboard the launcher showed. It neither hides KeyPath nor
    /// goes back to the other app, which would cover what has just opened.
    func leaveFrontAfterLauncher() {
        launcherSession?.frontIsTaken = true
    }

    /// Every KeyPath window that opens comes forward through here.
    func comeForwardForWindow() {
        windowsBroughtForward += 1
        leaveFrontAfterLauncher()
        appPresence.comeForward()
    }

    private func endLauncherSession(_ end: LauncherSession.End) {
        guard let session = launcherSession, !session.isOver else { return }
        launcherSession?.isOver = true
        AppLogger.shared.log(
            "🪟 [OverlayController] Launcher ended (\(end)) - putting back app hidden=\(session.appWasHidden), overlay hidden=\(session.keyboardWasHidden)"
        )
        if session.keyboardWasHidden, isVisible {
            isVisible = false
        }
        guard !session.frontIsTaken else { return }
        if session.appWasHidden {
            appPresence.hide()
        } else if end == .left, appPresence.isInFront() {
            // A choice brings its own app or window forward instead.
            session.returnToOtherApp?()
        }
    }

    static func launcherActionMessage(for action: KeyAction) -> String? {
        switch action {
        case let .launchApp(name, bundleId):
            return "launch:\(bundleId ?? name)"
        case let .openURL(urlString):
            let encoded = URLMappingFormatter.encodeForPushMessage(urlString)
            return "open:\(encoded)"
        case let .openFolder(path, _):
            return "folder:\(path)"
        case let .runScript(path, _):
            return "script:\(path)"
        default:
            return nil
        }
    }
}
