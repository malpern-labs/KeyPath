import Foundation
import KeyPathCore

extension LiveKeyboardOverlayController {
    // MARK: - Layer State

    func updateLayerName(_ layerName: String) {
        viewModel.isOnSwitchedLayer = ruleCollectionsManager?.isOnSwitchedLayer ?? false
        viewModel.updateLayer(layerName)
    }

    var currentLayerName: String {
        viewModel.currentLayerName
    }

    func lookupCurrentMapping(forKeyCode keyCode: UInt16) -> (layer: String, info: LayerKeyInfo)? {
        guard let info = viewModel.layerKeyMap[keyCode] else {
            return nil
        }
        return (layer: viewModel.currentLayerName, info: info)
    }

    func setLoadingLayerMap(_ isLoading: Bool) {
        viewModel.isLoadingLayerMap = isLoading
    }

    func setupLayerChangeObserver() {
        layerObserver = NotificationCenter.default.addObserver(for: KanataLayerChange.self) { [weak self] change in
            self?.handleLayerChange(change.layerName, source: change.source)
        }

        Foundation.NotificationCenter.default.addObserver(
            forName: Foundation.Notification.Name.kanataConfigChanged,
            object: nil,
            queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] (_: Foundation.Notification) in
            AppLogger.shared.info("🔔 [OverlayController] Received kanataConfigChanged notification - invalidating layer mappings")
            Task { @MainActor in
                self?.viewModel.invalidateLayerMappings()
            }
        }

        // A Vim pack switched between plain and Vim-term key names: rebuild the labels.
        Foundation.NotificationCenter.default.addObserver(
            forName: .vimKeyNameStyleChanged,
            object: nil,
            queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] (_: Foundation.Notification) in
            Task { @MainActor in
                self?.viewModel.invalidateLayerMappings()
            }
        }
    }

    /// A menu appears, changes or goes with its app, after the config that carries it has loaded.
    func observeWindowManagerMenu() {
        let service = WindowManagerMenuService.shared
        windowManagerMenuTask = Task { [weak self] in
            var shown = service.menu
            for await menu in Observations({ service.menu }) where menu != shown {
                shown = menu
                guard let self else { break }
                viewModel.invalidateLayerMappings()
            }
        }
    }

    /// KeyPath can switch to a layer that a key already holds open. The engine reports no change then.
    func observeSwitchedLayer(of manager: RuleCollectionsManager) {
        switchedLayerTask?.cancel()
        switchedLayerTask = Task { [weak self, weak manager] in
            for await switched in Observations({ manager?.isOnSwitchedLayer ?? false }) {
                guard let self else { break }
                viewModel.isOnSwitchedLayer = switched
            }
        }
    }

    func setupKeyInputObserver() {
        keyInputObserver = NotificationCenter.default.addObserver(for: KanataObservedKeyInput.self) { [weak self] observation in
            guard observation.action == .press else { return }
            guard let self else { return }
            let key = observation.key
            applyLayerRevealEffects(layerReveal.keyPressed(key))

            if let overrideLayer = oneShotOverride.clearOnKeyPress(key) {
                AppLogger.shared.pressedKey(
                    "🧭 [OverlayController] Clearing one-shot layer override '\(overrideLayer)' on key press: \(key)"
                )
            }

            // A legacy layer message can outlive its override when Kanata's
            // layer never changed. Escape restores the last engine layer.
            if KeyboardVisualizationViewModel.kanataNameToKeyCode(key) == 53,
               let engineLayer = ruleCollectionsManager?.currentLayerName,
               engineLayer.caseInsensitiveCompare(viewModel.liveLayerName) != .orderedSame
            {
                handleLayerChange(engineLayer, source: .kanata)
            }
        }
    }

    func handleLayerChange(_ layerName: String, source: KanataLayerChange.Source) {
        let normalized = layerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        handleLauncherLayerTransition(normalizedLayer: normalized)
        noteLayerForReveal(normalized)

        switch source {
        case .push:
            if normalized == "base" {
                oneShotOverride.clear()
            } else {
                oneShotOverride.activate(normalized)
            }
            updateLayerName(layerName)
        case .kanata:
            if normalized == "base" {
                oneShotOverride.clear()
            } else if oneShotOverride.shouldIgnoreKanataUpdate(normalizedLayer: normalized),
                      let overrideLayer = oneShotOverride.currentLayer
            {
                AppLogger.shared.debug(
                    "🧭 [OverlayController] Ignoring kanata layer '\(layerName)' while one-shot override '\(overrideLayer)' active"
                )
                return
            }
            updateLayerName(layerName)
        }
    }
}
