import Foundation
import KeyPathCore
import KeyPathRulesCore

extension MapperViewModel {
    // MARK: - Layer Management

    // System layers that cannot be deleted

    /// Get list of available layers (system + custom).
    /// Uses cached layer names refreshed from Kanata + rule collections.
    func getAvailableLayers() -> [String] {
        if availableLayers.isEmpty {
            return buildAvailableLayers(additional: [])
        }
        return availableLayers
    }

    /// Refresh cached layer names using RuntimeCoordinator + local rule collections.
    func refreshAvailableLayers() async {
        let tcpLayers = await kanataManager?.fetchLayerNamesFromKanata() ?? []
        let nextLayers = buildAvailableLayers(additional: tcpLayers)
        await MainActor.run {
            availableLayers = nextLayers
        }
    }

    private func buildAvailableLayers(additional: [String]) -> [String] {
        var layers = Set<String>(["base", "nav"])

        for layer in additional {
            layers.insert(layer.lowercased())
        }

        if let rulesManager {
            layers.formUnion(SavedRules(collections: rulesManager.ruleCollections, customRules: rulesManager.customRules).layersInUse)
        }

        // Sort with system layers first, then alphabetically
        return layers.sorted { lhs, rhs in
            let lhsSystem = LayerEdit.isBuiltIn(lhs)
            let rhsSystem = LayerEdit.isBuiltIn(rhs)
            if lhsSystem != rhsSystem { return lhsSystem }
            return lhs < rhs
        }
    }

    /// Check if a layer is a system layer (cannot be deleted)
    func isSystemLayer(_ layer: String) -> Bool {
        LayerEdit.isBuiltIn(layer)
    }

    /// Create a new layer with persistence and Leader key activator
    func createLayer(_ name: String) {
        guard !name.isEmpty else { return }

        // Sanitize the layer name
        let sanitizedName = LayerEdit.name(from: name)

        guard !sanitizedName.isEmpty else { return }

        // Check for duplicates
        let existingLayers = getAvailableLayers()
        if existingLayers.contains(where: { $0.lowercased() == sanitizedName }) {
            AppLogger.shared.warn("⚠️ [MapperViewModel] Layer already exists: \(sanitizedName)")
            setLayer(sanitizedName)
            return
        }

        // Create a RuleCollection for this layer with Leader key activator
        // Activator: first letter of layer name, from nav layer (Leader → letter)
        let activatorKey = String(sanitizedName.prefix(1))
        let targetLayer = RuleCollectionLayer.custom(sanitizedName)

        let collection = RuleCollection(
            id: UUID(),
            name: sanitizedName.capitalized,
            summary: "Custom layer: \(sanitizedName)",
            category: .custom,
            mappings: [],
            isEnabled: true,
            icon: "square.stack.3d.up",
            tags: ["custom-layer"],
            targetLayer: targetLayer,
            momentaryActivator: MomentaryActivator(
                input: activatorKey,
                targetLayer: targetLayer,
                sourceLayer: .navigation
            ),
            activationHint: "Leader → \(activatorKey.uppercased())",
            configuration: .list
        )

        // Select only a committed layer, and preserve navigation made while saving.
        if let rulesManager {
            let previousLayer = currentLayer
            Task {
                guard await rulesManager.addCollection(collection) else { return }
                AppLogger.shared.pressedKey("📚 [MapperViewModel] Created new layer: \(sanitizedName) (Leader → \(activatorKey.uppercased()))")
                await refreshAvailableLayers()
                if currentLayer == previousLayer { setLayer(sanitizedName) }
            }
        }
    }

    /// Select a system action for the output
    func selectSystemAction(_ action: SystemActionInfo) {
        guard action.isSupportedInDriverlessSession else {
            statusMessage = SystemActionInfo.driverlessMediaUnavailableReason
            statusIsError = true
            return
        }
        choose(.systemAction(action))
    }

    /// Make this action the output without saving it.
    func showSystemAction(_ action: SystemActionInfo) {
        output = .systemAction(action)
        clearShiftedOutput()
    }

    /// Show the URL input dialog
    func showURLInputDialog() {
        urlInputText = "https://"
        showingURLDialog = true
    }

    /// Submit the URL from the input dialog
    func submitURL() {
        let trimmed = urlInputText.trimmingCharacters(in: .whitespaces)

        // Validate URL (no spaces, not empty, not just "https://")
        guard !trimmed.isEmpty, !trimmed.contains(" "), trimmed != "https://", trimmed != "http://" else {
            statusMessage = String(localized: "Invalid URL")
            statusIsError = true
            return
        }

        if let behavior = outputPickerTarget.addedBehavior {
            showingURLDialog = false
            setAddedAction(KeyAction.openURL(trimmed).kanataOutput, for: behavior)
            return
        }

        showingURLDialog = false
        choose(.url(trimmed))

        Task {
            let favicon = await FaviconFetcher.shared.fetchFavicon(for: trimmed)
            // Another output may have been chosen meanwhile.
            if selectedURL == trimmed { output.kind = .url(trimmed, icon: favicon) }
        }
    }

    /// Extract domain from URL for display purposes
    func extractDomain(from url: String) -> String {
        KeyMappingFormatter.extractDomain(from: url)
    }

    // MARK: - Folder Mapping

    func selectFolder(path: String, name: String?) {
        choose(.folder(path: path, name: name))
    }

    // MARK: - Script Mapping

    struct PickedScript: Identifiable, Equatable {
        let path: String
        let name: String
        var id: String {
            path
        }
    }

    /// Scripts are off until the user allows them, and a key mapped to one would
    /// do nothing. Hold the pick and ask first. Returns false when already allowed.
    func holdUntilScriptsAllowed(
        _ script: PickedScript,
        security: ScriptSecurityService = .shared
    ) -> Bool {
        guard !security.isScriptExecutionEnabled else { return false }
        scriptAwaitingPermission = script
        return true
    }

    func selectScript(path: String, name: String?) {
        choose(.script(path: path, name: name))
    }
}
