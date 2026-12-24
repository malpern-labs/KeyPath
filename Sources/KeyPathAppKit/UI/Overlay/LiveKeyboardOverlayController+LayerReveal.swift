import AppKit
import KeyPathCore
import Observation

/// Automatic layer reveals never take ownership of a manually opened keyboard.
extension LiveKeyboardOverlayController {
    func noteLayerForReveal(_ normalizedLayer: String) {
        // The launcher layer runs its own show/hide session.
        guard normalizedLayer != "launcher" else { return }
        let preferences = PreferencesService.shared
        layerReveal.configuration = .make(
            displayMode: preferences.contextHUDDisplayMode,
            delay: preferences.hintDelay
        )
        // A sequence destination is a page of the current shortcut list.
        // Don't flash a second window on the way to its last key.
        if ContextHUDController.shared.sequenceHints.destination == normalizedLayer {
            applyLayerRevealEffects(layerReveal.stopAutomaticReveal())
            return
        }
        let effects = layerReveal.layerChanged(
            isBase: normalizedLayer == "base",
            overlayAlreadyVisible: window?.isVisible ?? false
        )
        applyLayerRevealEffects(effects)
    }

    func applyLayerRevealEffects(_ effects: [OverlayLayerRevealPolicy.Effect]) {
        for effect in effects {
            switch effect {
            case let .scheduleReveal(delay):
                layerRevealWorkItem?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.applyLayerRevealEffects(self.layerReveal.revealTimerFired())
                    }
                }
                layerRevealWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            case .cancelReveal:
                layerRevealWorkItem?.cancel()
                layerRevealWorkItem = nil
            case .show:
                revealForLayer()
            case let .scheduleConceal(delay):
                layerConcealWorkItem?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.applyLayerRevealEffects(self.layerReveal.concealTimerFired())
                    }
                }
                layerConcealWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            case .cancelConceal:
                layerConcealWorkItem?.cancel()
                layerConcealWorkItem = nil
            case .hide:
                AppLogger.shared.log("🫥 [OverlayController] Layer ended - hiding revealed overlay")
                hideWindow()
            }
        }
    }

    func observeAutomaticLayerDisplay() {
        let preferences = PreferencesService.shared
        layerDisplayTask = Task { [weak self] in
            let modes = Observations { preferences.contextHUDDisplayMode.showsKeyboard }
            for await enabled in modes {
                guard let self else { break }
                if !enabled {
                    applyLayerRevealEffects(layerReveal.stopAutomaticReveal())
                }
            }
        }
    }

    /// Shows the overlay without touching the saved visibility, the explicit-hide flag
    /// or app focus: an overlay revealed by a layer is not the user's open overlay.
    private func revealForLayer() {
        guard PreferencesService.shared.contextHUDDisplayMode.showsKeyboard,
              !hasAutoHiddenForCurrentSettingsSession, !isAppSuppressed
        else {
            _ = layerReveal.userTookControl()
            return
        }
        AppLogger.shared.log("👁️ [OverlayController] Layer held - revealing overlay")
        showWindow(showingHints: false)
    }
}
