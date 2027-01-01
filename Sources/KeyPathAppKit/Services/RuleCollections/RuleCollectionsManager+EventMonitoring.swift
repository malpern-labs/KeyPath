import Foundation
import KeyPathCore
import KeyPathPermissions
import KeyPathRulesCore
import Observation

extension RuleCollectionsManager {
    // MARK: - Event Monitoring

    /// Start listening for engine events (layer changes, action URIs, key input)
    /// over the running worker's control socket.
    func startEventMonitoring() {
        AppLogger.shared.log("🌐 [RuleCollectionsManager] Starting event monitoring")
        guard !TestEnvironment.isRunningTests else {
            AppLogger.shared.log("🌐 [RuleCollectionsManager] Skipping event monitoring (test environment)")
            return
        }

        eventMonitoringTask?.cancel()
        eventMonitoringTask = Task(priority: .background) { [weak self, eventListener, preferencesService] in
            guard !Task.isCancelled else { return }
            await eventListener.start(
                onLayerChange: { [weak self] layer in
                    guard let self else { return }
                    await MainActor.run {
                        self.updateActiveLayerName(layer)
                    }
                },
                onActionURI: { [weak self] actionURI in
                    guard let self else { return }
                    await MainActor.run {
                        self.handleActionURI(actionURI)
                    }
                },
                onUnknownMessage: { [weak self] message in
                    guard let self else { return }
                    await MainActor.run {
                        self.handleUnknownMessage(message)
                    }
                },
                onKeyInput: { observation in
                    // Feed investigation tracker for duplicate key analysis
                    let transition = await DuplicateKeyInvestigationTracker.shared.record(observation)
                    if DuplicateInvestigationSupport.isEnabled() {
                        AppLogger.shared.pressedKey(DuplicateInvestigationSupport.makeKeyTransitionLog(transition))
                    }

                    await MainActor.run {
                        NotificationCenter.default.post(observation)
                    }
                },
                onHoldActivated: { activation in
                    await MainActor.run {
                        NotificationCenter.default.post(activation)
                    }
                },
                onTapActivated: { activation in
                    await MainActor.run {
                        NotificationCenter.default.post(activation)
                    }
                },
                onOneShotActivated: { activation in
                    await MainActor.run {
                        NotificationCenter.default.post(activation)
                    }
                },
                onChordResolved: { resolution in
                    await MainActor.run {
                        NotificationCenter.default.post(resolution)
                    }
                },
                onTapDanceResolved: { resolution in
                    await MainActor.run {
                        NotificationCenter.default.post(resolution)
                    }
                },
                onHrmTrace: { trace in
                    await MainActor.run {
                        NotificationCenter.default.post(trace)
                    }
                },
                onCapabilitiesUpdated: { capabilities in
                    await MainActor.run {
                        NotificationCenter.default.post(KanataCapabilitiesUpdate(capabilities: capabilities))
                    }
                },
                onCapsWordChanged: { active in
                    await MainActor.run {
                        NotificationCenter.default.post(KanataCapsWordChange(active: active))
                    }
                },
                onEngineReloaded: { [weak self] in
                    guard let self else { return }
                    await MainActor.run { self.onEngineReloaded?() }
                },
                onSequenceChange: { change in
                    await MainActor.run {
                        NotificationCenter.default.post(change)
                    }
                },
                sequenceHintsEnabled: preferencesService.sequenceHintsEnabled
            )

            await Self.followSequenceHintPreference(preferencesService, on: eventListener)
        }
    }

    /// Sequence preferences and app exclusions update the same connection without
    /// keeping the rule manager alive for the lifetime of the subscription.
    static func followSequenceHintPreference(_ preferences: PreferencesService, on listener: KanataEventListener) async {
        let modes = Observations { preferences.sequenceHintsEnabled }
        for await enabled in modes {
            guard !Task.isCancelled else { return }
            await listener.setSequenceHintsEnabled(enabled)
        }
    }

    /// Handle a keypath:// action URI received via push-msg
    func handleActionURI(_ actionURI: KeyPathActionURI) {
        AppLogger.shared.log("🎯 [RuleCollectionsManager] Action URI: \(actionURI.url.absoluteString)")

        // Dispatch to ActionDispatcher
        ActionDispatcher.shared.dispatch(actionURI, origin: .engine)

        // Post to keystroke history (skip layer: URIs — already shown as layer dividers)
        if actionURI.action != "layer" {
            NotificationCenter.default.post(KanataActionDispatched(uri: actionURI))
        }

        // Also notify any external observers
        onActionURI?(actionURI)
    }

    /// Handle an unknown (non-keypath://) message
    /// These are typically icon/emphasis messages: "icon:arrow-left", "emphasis:h,j,k,l"
    func handleUnknownMessage(_ message: String) {
        AppLogger.shared.log("📨 [RuleCollectionsManager] Push message: \(message)")

        if let urlPayload = extractOpenURLPayload(from: message) {
            let decoded = URLMappingFormatter.decodeFromPushMessage(urlPayload)
            let encoded = URLMappingFormatter.encodeForPushMessage(decoded)
            if let actionURI = KeyPathActionURI(string: "open:\(encoded)") {
                _ = ActionDispatcher.shared.dispatch(actionURI, origin: .engine)
            }
        }

        // Forward icon and emphasis messages to keyboard visualization.
        NotificationCenter.default.post(KanataMessagePush(message: message))

        // Also notify external observers
        onUnknownMessage?(message)
    }

    func extractOpenURLPayload(from message: String) -> String? {
        guard message.lowercased().hasPrefix("open:") else { return nil }
        let payloadStart = message.index(message.startIndex, offsetBy: 5)
        let payload = String(message[payloadStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return payload.isEmpty ? nil : payload
    }

    /// Stop the event monitoring task and its underlying listener
    func stopEventMonitoring() async {
        eventMonitoringTask?.cancel()
        eventMonitoringTask = nil
        await eventListener.stop()
        AppLogger.shared.log("🌐 [RuleCollectionsManager] Stopped event monitoring")
    }
}
