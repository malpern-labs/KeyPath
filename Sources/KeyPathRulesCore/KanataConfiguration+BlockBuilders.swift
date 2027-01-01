import Foundation
import KeyPathCore

extension KanataConfiguration {
    // MARK: - Block builders

    struct LayerActivationPlan {
        let activatorKeysBySourceLayer: [RuleCollectionLayer: Set<String>]
        let hyperLinkedLayerInfos: [HyperLinkedLayerInfo]
        let oneShotLayers: Set<RuleCollectionLayer>
    }

    package struct CollectionBlock {
        let metadata: [String]
        let entries: [LayerEntry]
    }

    package struct LayerEntry {
        let sourceKey: String
        let baseOutput: String
        let layerOutputs: [RuleCollectionLayer: String]
    }

    package struct AliasDefinition {
        package let aliasName: String
        package let definition: String
        package let comment: String?

        package init(aliasName: String, definition: String, comment: String? = nil) {
            self.aliasName = aliasName
            self.definition = definition
            self.comment = comment
        }
    }

    /// Represents a chord mapping (simultaneous key presses)
    package struct ChordMapping {
        let inputKeys: String // Space-separated keys, e.g., "lsft rsft"
        let output: String // Output action, e.g., "caps"
        let description: String?
    }

    package static func buildCollectionBlocks(
        from collections: [RuleCollection],
        leaderKeyPreference: LeaderKeyPreference?,
        sequences: SequencesConfig? = nil,
        navActivationMode: ContextHUDTriggerMode = .tapToToggle,
        navHoldDelayMs: Int = 200,
        connectedDevices: [ConnectedDevice] = [],
        navigationKeyCodes: [UInt16],
        globalRequirePriorIdleMs: Int = 0
    ) -> ([CollectionBlock], [AliasDefinition], [RuleCollectionLayer], [ChordMapping], [String]) {
        var blocks: [CollectionBlock] = []
        var aliasDefinitions: [AliasDefinition] = []
        var additionalLayers: [RuleCollectionLayer] = []
        var chordMappings: [ChordMapping] = []
        var seenLayers = Set<RuleCollectionLayer>()
        var activatorBlocks: [CollectionBlock] = []
        var seenActivators: Set<String> = []
        let oneShotTimeoutMs = 65000 // Max-safe timeout (Kanata limit 65535)
        let oneShotPauseMs = 10
        let navHoldTimeoutToken = navHoldDelayMs == 200 ? "$hold-timeout" : "\(navHoldDelayMs)"

        let leaderMode = leaderKeyPreference?.navigationMode(navActivationMode, sequences: sequences) ?? navActivationMode

        // Generate primary leader key alias from system preference (independent of collections)
        if let pref = leaderKeyPreference, pref.enabled {
            let tapKey = KanataKeyConverter.convertToKanataKey(pref.key)
            let sequence = sequences.map { "(sequence \($0.clampedPauseLimitMs) hidden-suppressed)" }
            let tapOutput = pref.opensSequencesOnTap ? (sequence ?? tapKey) : tapKey
            // A quick re-press must still be able to hold Leader after a
            // literal tap, even when typing and entering a path back to back.
            let tapTimeout = sequence == nil ? "$tap-timeout" : "0"
            let layerName = pref.targetLayer.kanataName
            let aliasName = aliasSafeName(layer: pref.targetLayer, key: tapKey)

            // Add to additional layers if not base
            if pref.targetLayer != .base {
                if !seenLayers.contains(pref.targetLayer) {
                    seenLayers.insert(pref.targetLayer)
                    additionalLayers.append(pref.targetLayer)
                }
            }

            seenActivators.insert("\(RuleCollectionLayer.base.kanataName) \(aliasName)")

            // When global tap-hold-require-prior-idle is active, leader/layer keys
            // need (require-prior-idle 0) so they activate immediately during fast typing.
            // Inserted as trailing option inside the tap-hold, before the closing paren.
            let idleSuffix = globalRequirePriorIdleMs > 0 ? "\n    (require-prior-idle 0)" : ""

            let delay = pref.targetLayer == .navigation ? navHoldTimeoutToken : "$hold-timeout"
            let hold: String
            let comment: String
            if pref.startsSequenceOnRelease(sequences), let sequence {
                // The outer tap-hold protects normal typing rolls. Once held,
                // Navigation is immediate. A second key commits to Navigation
                // and cancels the release action. A bare release starts the
                // sequence in the same event queue, even in a type-ahead burst.
                // 65535 is Kanata's longest hold and safely disarms on expiry.
                hold = "(multi (layer-while-held \(layerName))\n      (tap-hold-press 0 65535 \(sequence) XX\(idleSuffix)))"
                comment = "tap: \(tapKey)  hold: \(pref.targetLayer.configName) layer  release alone: sequences"
            } else {
                if pref.targetLayer == .navigation, leaderMode == .tapToToggle {
                    hold = "(multi\n      (one-shot-pause-processing \(oneShotPauseMs))\n      (one-shot-press \(oneShotTimeoutMs) (layer-while-held \(layerName))))"
                } else {
                    hold = "(layer-while-held \(layerName))"
                }
                comment = "tap: \(sequence == nil ? tapKey : "sequences")  hold: \(pref.targetLayer.configName) layer"
            }

            aliasDefinitions.append(AliasDefinition(
                aliasName: aliasName,
                definition: "(tap-hold \(tapTimeout) \(delay) \(tapOutput)\n    \(hold)\(idleSuffix))",
                comment: comment
            ))

            let entry = LayerEntry(
                sourceKey: tapKey,
                baseOutput: "@\(aliasName)",
                layerOutputs: [:]
            )

            let metadata = [
                "  ;; === Primary Leader Key (System Preference) ===",
                "  ;; Input: \(pref.key)",
                "  ;; Activates: \(pref.targetLayer.configName)"
            ]
            activatorBlocks.append(CollectionBlock(metadata: metadata, entries: [entry]))
        }

        let activationPlan = makeLayerActivationPlan(
            collections: collections,
            leaderKeyPreference: leaderKeyPreference,
            navActivationMode: leaderMode
        )
        let activatorKeysBySourceLayer = activationPlan.activatorKeysBySourceLayer
        let hyperLinkedLayerInfos = activationPlan.hyperLinkedLayerInfos
        let oneShotLayers = activationPlan.oneShotLayers

        let holdMarkers = heldLayerMarkers(in: collections, oneShotLayers: oneShotLayers)

        func wrapWithOneShotExit(
            _ output: String,
            layer: RuleCollectionLayer,
            sourceKey: String
        ) -> String {
            guard layer != .base, oneShotLayers.contains(layer) else { return output }
            if activatorKeysBySourceLayer[layer]?.contains(sourceKey) == true { return output }
            // Release the one-shot layer before emitting the mapped action.
            // `(release-layer ...)` inside a `multi` silently swallows subsequent
            // modifier-prefixed tokens (e.g. C-up, M-left) in kanata's runtime,
            // so we expand them to their explicit multi form first
            // (`(multi lctl up)`). Plain key outputs and already-S-expression
            // outputs pass through unchanged.
            let expandedOutput = expandOutputForMultiWrapping(output)
            let exit = "(multi (release-layer \(layer.kanataName)) \(expandedOutput))"
            return whileHeld(output, otherwise: exit, markers: holdMarkers[layer] ?? [])
        }

        /// When a modifier-prefixed output like `C-up` or `M-S-z` needs to be
        /// placed inside a `(multi ...)` action that also contains
        /// `(release-layer ...)`, kanata drops the key emission on its floor.
        /// Expand to the explicit `(multi mod1 mod2 key)` form in that case.
        /// Leaves non-prefix outputs (`down`, `f11`, `(push-msg ...)`) alone.
        func expandOutputForMultiWrapping(_ output: String) -> String {
            let trimmed = output.trimmingCharacters(in: .whitespaces)
            // Already an S-expression — pass through.
            if trimmed.hasPrefix("("), trimmed.hasSuffix(")") { return trimmed }
            // No modifier prefix — plain key.
            let modifierPrefixes = ["C-", "M-", "A-", "S-", "RA-", "RM-", "RC-", "RS-", "AG-"]
            guard modifierPrefixes.contains(where: { trimmed.uppercased().hasPrefix($0) }) else {
                return trimmed
            }
            // Expand to explicit `(multi lctl up)` form.
            return Self.convertSingleKeyToForkFormat(trimmed)
        }

        // Precompute mapped keys for non-base layers to avoid blocking keys mapped by other collections.
        var layerMappedKeys: [RuleCollectionLayer: Set<String>] = [:]

        for collection in collections where collection.isEnabled {
            let mappings = effectiveMappings(for: collection)
            let regularMappings = mappings.filter { KanataKeyConverter.chordKeys(in: $0.input) == nil }
            let inputs = regularMappings.map { KanataKeyConverter.convertToKanataKey($0.input) }
            var existing = layerMappedKeys[collection.targetLayer, default: []]
            existing.formUnion(inputs)
            layerMappedKeys[collection.targetLayer] = existing
        }

        for collection in collections where collection.targetLayer != .base {
            if !seenLayers.contains(collection.targetLayer) {
                seenLayers.insert(collection.targetLayer)
                additionalLayers.append(collection.targetLayer)
            }
        }

        for collection in collections {
            guard collection.isEnabled, let activator = collection.momentaryActivator else { continue }

            // Skip "hyper" activators - they're integrated into the hyper hold action
            // (handled by KanataBehaviorRenderer via hyperLinkedLayerInfos set above)
            if activator.input.lowercased() == "hyper" {
                continue
            }

            let tapKey = KanataKeyConverter.convertToKanataKey(activator.input)
            let tapOutput = tapKey
            // One key can open a layer from two others, each with its own alias.
            let plainAlias = aliasSafeName(layer: activator.targetLayer, key: tapKey)
            let sharesAlias = aliasDefinitions.contains { $0.aliasName == plainAlias }
            let aliasName = sharesAlias ? "\(plainAlias)_from_\(activator.sourceLayer.kanataName)" : plainAlias
            if seenActivators.insert("\(activator.sourceLayer.kanataName) \(plainAlias)").inserted {
                let layerName = activator.targetLayer.kanataName

                // For chained layers (sourceLayer != .base), use one-shot-press instead of tap-hold
                // This allows quick entry to nested layers without requiring hold
                let definition = if activator.sourceLayer == .base {
                    if activator.targetLayer == .navigation {
                        switch leaderMode {
                        case .holdToShow:
                            // Hold-to-show: layer deactivates on key release (standard layer-while-held)
                            "(tap-hold $tap-timeout \(navHoldTimeoutToken) \(tapOutput)\n    (layer-while-held \(layerName)))"
                        case .tapToToggle:
                            // Tap-to-toggle: layer stays active until next key (one-shot)
                            "(tap-hold $tap-timeout \(navHoldTimeoutToken) \(tapOutput)\n    (multi\n      (one-shot-pause-processing \(oneShotPauseMs))\n      (one-shot-press \(oneShotTimeoutMs) (layer-while-held \(layerName)))))"
                        }
                    } else {
                        // Standard tap-hold for base layer activators
                        "(tap-hold $tap-timeout $hold-timeout \(tapOutput)\n    (layer-while-held \(layerName)))"
                    }
                } else {
                    // One-shot for chained layers (e.g., nav → window, nav → sym)
                    // Activates target layer until next key press (or timeout).
                    "(multi (one-shot-pause-processing \(oneShotPauseMs)) (one-shot-press \(oneShotTimeoutMs) (layer-while-held \(layerName))))"
                }
                aliasDefinitions.append(AliasDefinition(
                    aliasName: aliasName,
                    definition: definition,
                    comment: "tap: \(tapOutput)  hold: \(activator.targetLayer.configName) layer"
                ))

                // Determine where to place the activator
                let entry = if activator.sourceLayer == .base {
                    LayerEntry(
                        sourceKey: tapKey,
                        baseOutput: "@\(aliasName)",
                        layerOutputs: [:]
                    )
                } else {
                    // Chained activator: place in source layer, passthrough in base
                    LayerEntry(
                        sourceKey: tapKey,
                        baseOutput: tapKey, // Passthrough in base layer
                        layerOutputs: [activator.sourceLayer: "@\(aliasName)"]
                    )
                }
                let metadata = metadataLines(for: activator, indent: "  ")
                activatorBlocks.append(CollectionBlock(metadata: metadata, entries: [entry]))
            }
        }

        for collection in collections where collection.isEnabled {
            var metadata = metadataLines(for: collection, indent: "  ", status: "enabled")

            // Handle special display styles: generate mappings from config
            let effectiveMappings = effectiveMappings(for: collection, globalRequirePriorIdleMs: globalRequirePriorIdleMs)
            // Sequence actions live in defseq and on Leader, with no base key of their own.
            if case .sequences = collection.configuration, effectiveMappings.isEmpty { continue }

            var regularMappings: [KeyMapping] = []
            let chordCountBefore = chordMappings.count
            for mapping in effectiveMappings {
                guard let keys = KanataKeyConverter.chordKeys(in: mapping.input) else {
                    regularMappings.append(mapping)
                    continue
                }
                let inputKeys = keys.map(KanataKeyConverter.convertToKanataKey).joined(separator: " ")
                let output = KanataKeyConverter.convertToKanataSequence(mapping.action.kanataOutput)
                chordMappings.append(ChordMapping(inputKeys: inputKeys, output: output, description: mapping.description))
            }

            if regularMappings.isEmpty {
                if chordMappings.count > chordCountBefore {
                    // Collection has only chord mappings - add metadata comment
                    metadata.append("  ;; (chord mappings in defchordsv2 block)")
                } else {
                    metadata.append("  ;; (no mappings)")
                }
                blocks.append(CollectionBlock(metadata: metadata, entries: []))
                continue
            }
            var entries = regularMappings.map { mapping -> LayerEntry in
                let sourceKey = KanataKeyConverter.convertToKanataKey(mapping.input)
                var layerOutputs: [RuleCollectionLayer: String] = [:]

                let trimmedOutput = mapping.action.kanataOutput.trimmingCharacters(in: .whitespacesAndNewlines)

                // Determine the output action based on behavior or simple output
                var layerOutput: String
                if let behavior = mapping.behavior {
                    // Advanced behavior (tap-hold, tap-dance) - use renderer
                    // Pass hyperLinkedLayerInfos so "hyper" hold action includes linked layer activations
                    // Create alias for complex behaviors to keep deflayer clean
                    let aliasName = behaviorAliasName(for: mapping, layer: collection.targetLayer)
                    let rendered = renderMappingWithHeldLayer(
                        mapping, aliasName: aliasName,
                        hyperLinkedLayerInfos: hyperLinkedLayerInfos,
                        oneShotLayers: oneShotLayers
                    )
                    let behaviorComment: String? = switch behavior {
                    case let .dualRole(dr):
                        "tap: \(dr.tapActionString)  hold: \(dr.holdActionString)"
                    default:
                        nil
                    }
                    aliasDefinitions.append(AliasDefinition(aliasName: aliasName, definition: rendered, comment: behaviorComment))
                    layerOutput = "@\(aliasName)"
                } else if mapping.requiresFork {
                    // Generate fork alias for mappings with modifier-specific outputs
                    let aliasName = forkAliasName(for: mapping, layer: collection.targetLayer)
                    let forkDef = buildForkDefinition(for: mapping)
                    aliasDefinitions.append(AliasDefinition(aliasName: aliasName, definition: forkDef))
                    layerOutput = "@\(aliasName)"
                } else if trimmedOutput.hasPrefix("("), trimmedOutput.count > 1 {
                    // Complex action (push-msg, multi, etc.) - needs alias
                    let aliasName = actionAliasName(for: mapping, layer: collection.targetLayer)
                    aliasDefinitions.append(AliasDefinition(aliasName: aliasName, definition: trimmedOutput))
                    layerOutput = "@\(aliasName)"
                } else {
                    // Simple output (key name)
                    layerOutput = KanataKeyConverter.convertToKanataSequence(trimmedOutput)
                }

                // Per-device switch wrapping: if this key has device overrides,
                // wrap the output in a (switch ((device N)) ...) expression
                if let overrides = mapping.deviceOverrides, !overrides.isEmpty {
                    let devices = connectedDevices
                    if devices.isEmpty {
                        AppLogger.shared.debug("⚠️ [ConfigGen] Device overrides on key '\(mapping.input)' but the generation input has no connected devices — using default output only")
                    }
                    let switchExpr = renderDeviceSwitchExpression(
                        defaultOutput: layerOutput,
                        overrides: overrides,
                        connectedDevices: devices,
                        inputKey: mapping.input
                    )
                    let aliasName = deviceSwitchAliasName(for: mapping, layer: collection.targetLayer)
                    aliasDefinitions.append(AliasDefinition(aliasName: aliasName, definition: switchExpr))
                    layerOutput = "@\(aliasName)"
                }

                if collection.targetLayer != .base {
                    // Hyper one-shot launcher mappings use Kanata's own consumption.
                    // Preserve the explicit exit behavior of existing raw mappings.
                    if collection.configuration.launcherGridConfig?.hyperTriggerMode == .tap
                        || trimmedOutput.contains("layer:base")
                    {
                        layerOutputs[collection.targetLayer] = layerOutput
                    } else {
                        layerOutputs[collection.targetLayer] = wrapWithOneShotExit(
                            layerOutput, layer: collection.targetLayer, sourceKey: sourceKey
                        )
                    }
                }
                let baseOutput: String =
                    if collection.targetLayer == .base {
                        layerOutput
                    } else {
                        sourceKey
                    }
                return LayerEntry(
                    sourceKey: sourceKey,
                    baseOutput: baseOutput,
                    layerOutputs: layerOutputs
                )
            }

            // For Vim collection: optionally block unmapped keys in navigation layer
            if collection.id == RuleCollectionIdentifier.vimNavigation,
               collection.targetLayer != .base
            {
                let mappedKeys = layerMappedKeys[collection.targetLayer] ?? Set(entries.map(\.sourceKey))
                // Skip ALL activator keys that target this layer, not just Vim's own activator
                // This prevents blocking layer-switch keys like "w" (Nav → Window)
                let keysToSkip = activatorKeysBySourceLayer[collection.targetLayer] ?? []
                let extraKeys = Self.navigationUnmappedKeys(
                    excluding: mappedKeys,
                    skipping: keysToSkip,
                    keyCodes: navigationKeyCodes
                )
                let blockedEntries = extraKeys.map { key in
                    let layerOutput = wrapWithOneShotExit(
                        "XX",
                        layer: collection.targetLayer,
                        sourceKey: key
                    )
                    return LayerEntry(
                        sourceKey: key,
                        baseOutput: key, // base layer keeps normal behavior
                        layerOutputs: [collection.targetLayer: layerOutput] // nav layer blocks output
                    )
                }
                entries.append(contentsOf: blockedEntries)
            }

            blocks.append(CollectionBlock(metadata: metadata, entries: entries))
        }

        if !oneShotLayers.isEmpty {
            var layerOutputs: [RuleCollectionLayer: String] = [:]
            for layer in oneShotLayers {
                // Release the layer without sending Escape to the current app.
                let exit = "(multi (release-layer \(layer.kanataName)) XX)"
                let heldOutput = blocks.reversed().lazy.flatMap(\.entries).first {
                    $0.sourceKey == "esc" && $0.layerOutputs[layer] != nil
                }?.layerOutputs[layer] ?? "esc"
                layerOutputs[layer] = whileHeld(heldOutput, otherwise: exit, markers: holdMarkers[layer] ?? [])
            }
            let entry = LayerEntry(
                sourceKey: KanataKeyConverter.convertToKanataKey("esc"),
                baseOutput: KanataKeyConverter.convertToKanataKey("esc"),
                layerOutputs: layerOutputs
            )
            let metadata = [
                "  ;; === One-Shot Cancel (Esc) ===",
                "  ;; Cancels the active one-shot layer"
            ]
            blocks.append(CollectionBlock(metadata: metadata, entries: [entry]))
        }

        // Scan alias definitions for layer references (layer-while-held, layer-switch, layer-toggle)
        // that aren't already in additionalLayers. This catches cases where a collection
        // (e.g., Home Row Layer Toggles in toggle mode) generates hold actions referencing
        // layers whose source collection isn't enabled. Without the matching deflayer:
        //   - layer-while-held / layer-switch fail at runtime (silent no-op).
        //   - layer-toggle fails at kanata --check time (config rejected entirely).
        // The stub deflayer keeps kanata happy; the keys then degrade to transparent.
        let layerRefPattern = #/\((?:layer-while-held|layer-switch|layer-toggle)\s+([\w-]+)\)/#
        for alias in aliasDefinitions {
            for match in alias.definition.matches(of: layerRefPattern) {
                let layerName = String(match.1)
                let layer = RuleCollectionLayer(kanataName: layerName)
                guard layer != .base, !seenLayers.contains(layer) else { continue }
                seenLayers.insert(layer)
                additionalLayers.append(layer)
            }
        }

        return (activatorBlocks + blocks, aliasDefinitions, additionalLayers, chordMappings, holdMarkers.values.flatMap { $0 }.sorted())
    }

    private static func heldLayerMarkers(
        in collections: [RuleCollection], oneShotLayers: Set<RuleCollectionLayer>
    ) -> [RuleCollectionLayer: Set<String>] {
        var markers: [RuleCollectionLayer: Set<String>] = [:]
        for collection in collections where collection.isEnabled {
            for mapping in effectiveMappings(for: collection) where KanataKeyConverter.chordKeys(in: mapping.input) == nil {
                guard case let .dualRole(behavior)? = mapping.behavior,
                      let name = behavior.holdAction.heldLayerName else { continue }
                let layer = RuleCollectionLayer(kanataName: name)
                guard oneShotLayers.contains(layer) else { continue }
                let alias = behaviorAliasName(for: mapping, layer: collection.targetLayer)
                markers[layer, default: []].insert("kp-held-\(alias)")
            }
        }
        return markers
    }

    private static func renderMappingWithHeldLayer(
        _ mapping: KeyMapping, aliasName: String,
        hyperLinkedLayerInfos: [HyperLinkedLayerInfo],
        oneShotLayers: Set<RuleCollectionLayer>
    ) -> String {
        guard case var .dualRole(behavior)? = mapping.behavior,
              let name = behavior.holdAction.heldLayerName, name != "base"
        else {
            return KanataBehaviorRenderer.render(mapping, hyperLinkedLayerInfos: hyperLinkedLayerInfos)
        }

        let layer = RuleCollectionLayer(kanataName: name)
        let hold = "(layer-while-held \(layer.kanataName))"
        if oneShotLayers.contains(layer) {
            let marker = "kp-held-\(aliasName)"
            behavior.holdAction = .rawKanata("(multi \(hold) (on-press-fakekey \(marker) press) (on-release-fakekey \(marker) release))")
        } else {
            behavior.holdAction = .rawKanata(hold)
        }
        return KanataBehaviorRenderer.renderDualRole(behavior, hyperLinkedLayerInfos: hyperLinkedLayerInfos)
    }

    /// A physical hold and a one-shot shortcut can enter the same layer. Only
    /// the one-shot should exit on an output key, so held bindings mark their lifetime.
    private static func whileHeld(_ output: String, otherwise: String, markers: Set<String>) -> String {
        guard !markers.isEmpty else { return otherwise }
        let conditions = markers.sorted().map { "(input virtual \($0))" }.joined(separator: " ")
        return "(switch (\(conditions)) \(output) break () \(otherwise) break)"
    }

    static func makeLayerActivationPlan(
        collections: [RuleCollection],
        leaderKeyPreference: LeaderKeyPreference?,
        navActivationMode: ContextHUDTriggerMode = .tapToToggle
    ) -> LayerActivationPlan {
        // Collect all activator keys for each source layer to avoid blocking them.
        var activatorKeysBySourceLayer: [RuleCollectionLayer: Set<String>] = [:]

        // Include the primary leader key in activator tracking.
        if let pref = leaderKeyPreference, pref.enabled {
            let tapKey = KanataKeyConverter.convertToKanataKey(pref.key)
            activatorKeysBySourceLayer[.base, default: []].insert(tapKey)
        }

        for collection in collections {
            guard collection.isEnabled, let activator = collection.momentaryActivator else { continue }
            let tapKey = KanataKeyConverter.convertToKanataKey(activator.input)
            activatorKeysBySourceLayer[activator.sourceLayer, default: []].insert(tapKey)
        }

        // Detect layers that should be activated when "hyper" is triggered.
        // These are collections with momentaryActivator.input == "hyper" (like Quick Launcher).
        // Since "hyper" isn't a physical key, we integrate these layers into the hyper hold action
        // of collections like Caps Lock Remap that output hyper on hold.
        let hyperLinkedLayerInfos: [HyperLinkedLayerInfo] = collections
            .filter(\.isEnabled)
            .compactMap { collection -> HyperLinkedLayerInfo? in
                guard let activator = collection.momentaryActivator,
                      activator.input.lowercased() == "hyper"
                else {
                    return nil
                }
                // Get trigger mode from launcher config if available.
                let triggerMode: HyperTriggerMode = collection.configuration.launcherGridConfig?.hyperTriggerMode ?? .hold
                return HyperLinkedLayerInfo(layerName: activator.targetLayer.kanataName, triggerMode: triggerMode)
            }
            // Two collections may open one layer. Hyper turns it on once.
            .reduce(into: []) { infos, info in
                if !infos.contains(where: { $0.layerName == info.layerName }) { infos.append(info) }
            }

        // Layers that should behave as one-shot (stay active until next key press).
        // Navigation layer is only one-shot in tapToToggle mode; holdToShow uses plain layer-while-held.
        var oneShotLayers = Set<RuleCollectionLayer>()
        if let pref = leaderKeyPreference, pref.enabled, pref.targetLayer == .navigation,
           navActivationMode == .tapToToggle
        {
            oneShotLayers.insert(pref.targetLayer)
        }
        for collection in collections where collection.isEnabled {
            guard let activator = collection.momentaryActivator else { continue }
            guard activator.input.lowercased() != "hyper" else { continue }
            if activator.targetLayer == .navigation, navActivationMode == .tapToToggle {
                oneShotLayers.insert(activator.targetLayer)
            }
            if activator.sourceLayer != .base {
                oneShotLayers.insert(activator.targetLayer)
            }
        }

        return LayerActivationPlan(
            activatorKeysBySourceLayer: activatorKeysBySourceLayer,
            hyperLinkedLayerInfos: hyperLinkedLayerInfos,
            oneShotLayers: oneShotLayers
        )
    }

    package static func effectiveMappings(for collection: RuleCollection, globalRequirePriorIdleMs: Int = 0) -> [KeyMapping] {
        /// The longest pause remains the defcfg default. A shorter pause (even
        /// zero) must stay local to its pack when both home row packs are on.
        func idleOverride(_ timing: TimingConfig) -> Int? {
            timing.requirePriorIdleMs < globalRequirePriorIdleMs ? max(0, timing.requirePriorIdleMs) : nil
        }

        return switch collection.configuration {
        case let .homeRowMods(config):
            generateHomeRowModsMappings(from: config, priorIdleOverrideMs: idleOverride(config.timing))
        case let .homeRowLayerToggles(config):
            generateHomeRowLayerTogglesMappings(from: config, priorIdleOverrideMs: idleOverride(config.timing))
        case let .chordGroups(config):
            generateChordGroupsMappings(from: config)
        case .tapHoldPicker:
            generateTapHoldPickerMappings(from: collection)
        case .layerPresetPicker:
            generateLayerPresetMappings(from: collection)
        case let .launcherGrid(config):
            generateLauncherGridMappings(from: config)
        case let .autoShiftSymbols(config):
            generateAutoShiftSymbolsMappings(from: config)
        case let .keyRepeatControl(config):
            config.perKeyOverrides.map { override in
                KeyMapping(input: override.key, action: .keystroke(key: override.key))
            }
        case .list, .table, .singleKeyPicker, .sequences:
            collection.mappings
        }
    }

    /// Safety net: detect duplicate alias names and keep only the last definition
    /// so kanata doesn't reject the config outright.
    ///
    /// The primary defense is `AdmissionEngine.conflicts(in:leaderKey:)()` which
    /// blocks config writes when collections overlap. This function catches edge
    /// cases that slip past (e.g., aliases generated from non-mapping paths).
    /// It logs warnings so the root cause is visible in diagnostics.
    package static func deduplicateAliases(_ aliases: [AliasDefinition]) -> [AliasDefinition] {
        var seen: [String: Int] = [:]
        var result: [AliasDefinition] = []

        for alias in aliases {
            if let existingIndex = seen[alias.aliasName] {
                AppLogger.shared
                    .errorUnlessQuietTest(
                        "🚨 [ConfigGen] Duplicate alias '\(alias.aliasName)' — this should have been caught by conflict detection. Keeping last definition as safety fallback. First: '\(result[existingIndex].definition.prefix(80))' → Replaced by: '\(alias.definition.prefix(80))'"
                    )
                result[existingIndex] = alias
            } else {
                seen[alias.aliasName] = result.count
                result.append(alias)
            }
        }

        if result.count < aliases.count {
            AppLogger.shared.errorUnlessQuietTest("🚨 [ConfigGen] Had to deduplicate \(aliases.count - result.count) alias(es) — investigate why conflict detection missed this")
        }

        return result
    }

    static func deduplicateBlocks(_ blocks: [CollectionBlock]) -> [CollectionBlock] {
        // Merge entries with the same source key instead of just keeping the first one.
        // This ensures layer-specific mappings (like launcher in launcher layer) aren't lost
        // when another collection (like Vim) also uses the same keys in a different layer.
        var mergedEntries: [String: LayerEntry] = [:]
        var entriesByBlock: [[String]] = [] // Track which keys belong to which block
        var keyOrder: [String] = [] // Preserve insertion order

        for block in blocks {
            var blockKeys: [String] = []
            for entry in block.entries {
                if let existing = mergedEntries[entry.sourceKey] {
                    // Merge layer outputs from this entry into the existing one
                    var combinedLayerOutputs = existing.layerOutputs
                    for (layer, output) in entry.layerOutputs {
                        combinedLayerOutputs[layer] = output
                    }
                    // When one entry is an identity passthrough (baseOutput == sourceKey)
                    // and the other has a real behavior, prefer the behavior. This lets
                    // tap-hold configs win over collections that claim the key in defsrc
                    // only for their non-base layer mappings.
                    let existingIsPassthrough = existing.baseOutput == existing.sourceKey
                    let entryIsPassthrough = entry.baseOutput == entry.sourceKey
                    let bestBase: String
                    if existingIsPassthrough, !entryIsPassthrough {
                        bestBase = entry.baseOutput
                        AppLogger.shared.debug("🔀 [ConfigDedup] Key '\(entry.sourceKey)': behavior '\(entry.baseOutput)' wins over passthrough")
                    } else if !existingIsPassthrough, !entryIsPassthrough, existing.baseOutput != entry.baseOutput {
                        bestBase = existing.baseOutput
                        AppLogger.shared.log("⚠️ [ConfigDedup] Key '\(entry.sourceKey)': competing behaviors — kept '\(existing.baseOutput)', dropped '\(entry.baseOutput)'")
                    } else {
                        bestBase = existing.baseOutput
                    }
                    mergedEntries[entry.sourceKey] = LayerEntry(
                        sourceKey: existing.sourceKey,
                        baseOutput: bestBase,
                        layerOutputs: combinedLayerOutputs
                    )
                } else {
                    // New key - add it
                    mergedEntries[entry.sourceKey] = entry
                    keyOrder.append(entry.sourceKey)
                }
                blockKeys.append(entry.sourceKey)
            }
            entriesByBlock.append(blockKeys)
        }

        // Rebuild blocks with merged entries, keeping original block structure
        var result: [CollectionBlock] = []
        var usedKeys: Set<String> = []

        for (index, block) in blocks.enumerated() {
            let blockKeySet = Set(entriesByBlock[index])
            var uniqueEntries: [LayerEntry] = []
            for key in keyOrder {
                guard blockKeySet.contains(key), !usedKeys.contains(key) else { continue }
                if let entry = mergedEntries[key] {
                    uniqueEntries.append(entry)
                    usedKeys.insert(key)
                }
            }
            result.append(CollectionBlock(metadata: block.metadata, entries: uniqueEntries))
        }

        return result
    }

    /// Build a deterministic list of unmapped keys on the specified physical layout to block in navigation layer.
    /// Excludes modifier keys and any keys already mapped.
    /// - Parameters:
    ///   - mappedKeys: Keys that are already mapped (will not be blocked)
    ///   - extraSkips: Additional keys to skip (e.g., layer activator key)
    ///   - keyCodes: Key codes on the selected physical keyboard
    static func navigationUnmappedKeys(
        excluding mappedKeys: Set<String>,
        skipping extraSkips: Set<String> = [],
        keyCodes: [UInt16]
    ) -> [String] {
        // Skip modifier/utility keys and any explicitly provided skips (e.g., activator key)
        let defaultSkips: Set = [
            "leftmeta", "rightmeta", "leftctrl", "rightctrl",
            "leftalt", "rightalt", "leftshift", "rightshift",
            "capslock", "fn"
        ]
        let skip = defaultSkips.union(extraSkips)

        let keys = keyCodes.compactMap { keyCode -> String? in
            let name = KanataKeyCodeMap.overlayName(for: keyCode).lowercased()
            // Skip unknown keycodes
            guard !name.hasPrefix("unknown-") else { return nil }
            // Early skip via the raw kanata name (covers defaults like "leftmeta").
            guard !skip.contains(name) else { return nil }
            let converted = KanataKeyConverter.convertToKanataKey(name)
            let kanata = normalizeInternationalKey(converted)
            // Second skip pass against the *converted* kanata name so callers
            // that pass activator keys in kanata form (e.g. ";" rather than
            // "semicolon") correctly exclude them. Without this, nested-layer
            // activators from source layers like nav get silently replaced by
            // an "XX blocker" entry, breaking their runtime activation.
            guard !skip.contains(kanata) else { return nil }
            guard !mappedKeys.contains(kanata) else { return nil }
            return kanata
        }

        return Array(Set(keys)).sorted()
    }

    static func normalizeInternationalKey(_ key: String) -> String {
        switch key {
        case "hangeul", "hangul", "lang1":
            "kana"
        case "hanja", "lang2":
            "eisu"
        default:
            key
        }
    }

    static func aliasSafeName(layer: RuleCollectionLayer, key: String) -> String {
        let sanitized =
            key
                .replacingOccurrences(of: "-", with: "_")
                .replacingOccurrences(of: " ", with: "_")
        return "layer_\(layer.kanataName)_\(sanitized)"
    }

    /// Generate alias name for fork-based modifier detection
    static func forkAliasName(for mapping: KeyMapping, layer: RuleCollectionLayer) -> String {
        let sanitized =
            mapping.input
                .replacingOccurrences(of: "-", with: "_")
                .replacingOccurrences(of: " ", with: "_")
        return "fork_\(layer.kanataName)_\(sanitized)"
    }

    /// Generate alias name for advanced behavior (tap-hold, tap-dance)
    static func behaviorAliasName(for mapping: KeyMapping, layer: RuleCollectionLayer) -> String {
        let sanitized =
            mapping.input
                .replacingOccurrences(of: "-", with: "_")
                .replacingOccurrences(of: " ", with: "_")
        return "beh_\(layer.kanataName)_\(sanitized)"
    }

    /// The alias names `buildCollectionBlocks` would emit for a regular (non-chord)
    /// mapping on the given layer, mirroring its path selection. Used by conflict
    /// detection to catch alias-name collisions from key sanitization (#462) — e.g.
    /// `caps-lock` and `caps_lock` both producing `beh_base_caps_lock`. Returns
    /// empty for simple key outputs, which emit no alias.
    package static func generatedAliasNames(for mapping: KeyMapping, layer: RuleCollectionLayer) -> [String] {
        var names: [String] = []
        let trimmedOutput = mapping.action.kanataOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if mapping.behavior != nil {
            names.append(behaviorAliasName(for: mapping, layer: layer))
        } else if mapping.requiresFork {
            names.append(forkAliasName(for: mapping, layer: layer))
        } else if trimmedOutput.hasPrefix("("), trimmedOutput.count > 1 {
            names.append(actionAliasName(for: mapping, layer: layer))
        }
        // A per-device override wraps the output in an additional `dev_` alias,
        // emitted regardless of which (if any) base alias was chosen above.
        if let overrides = mapping.deviceOverrides, !overrides.isEmpty {
            names.append(deviceSwitchAliasName(for: mapping, layer: layer))
        }
        return names
    }

    /// Generate alias name for complex actions (push-msg, multi, etc.)
    static func actionAliasName(for mapping: KeyMapping, layer: RuleCollectionLayer) -> String {
        let sanitized =
            mapping.input
                .replacingOccurrences(of: "-", with: "_")
                .replacingOccurrences(of: " ", with: "_")
        return "act_\(layer.kanataName)_\(sanitized)"
    }

    /// Build fork definition for modifier-aware mappings
    /// Fork syntax: (fork default-action alternate-action (trigger-keys))
    /// Note: Inside fork, modifier prefixes like m-right must be (multi lmet right)
    static func buildForkDefinition(for mapping: KeyMapping) -> String {
        let defaultOutput = normalizeForkOutput(convertToForkAction(mapping.action.kanataOutput))

        // Shift modifier takes precedence
        if let shiftedOutput = mapping.shiftedOutput {
            let shiftOutput = normalizeForkOutput(convertToForkAction(shiftedOutput))
            return "(fork \(defaultOutput) \(shiftOutput) (lsft rsft))"
        }

        // Ctrl modifier
        if let ctrlOutput = mapping.ctrlOutput {
            let ctrlOutputConverted = normalizeForkOutput(convertToForkAction(ctrlOutput))
            return "(fork \(defaultOutput) \(ctrlOutputConverted) (lctl rctl))"
        }

        // Fallback (shouldn't reach here if requiresFork is true)
        return defaultOutput
    }

    /// Convert a key output to a fork-compatible action
    /// - Single keys with modifiers: (multi modifier key) format
    /// - Multi-key sequences: (macro ...) with chord syntax inside
    static func convertToForkAction(_ output: String) -> String {
        let tokens = output.split(separator: " ").map(String.init)

        if tokens.count > 1 {
            // Multi-key sequence -> wrap in macro
            // Inside macro, chord syntax (M-right) works and requires UPPERCASE prefixes
            let converted = tokens.map { KanataKeyConverter.convertToKanataKeyForMacro($0) }
            return "(macro \(converted.joined(separator: " ")))"
        } else if let single = tokens.first {
            // Single key - must use (multi ...) format for modifiers inside fork
            return convertSingleKeyToForkFormat(single)
        }
        return output
    }

    /// Normalize modifier-prefixed outputs inside fork actions.
    /// If an output looks like a modified key (e.g., m-right), convert to (multi ...).
    static func normalizeForkOutput(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)

        // Leave complex actions or multi-token outputs alone.
        if trimmed.hasPrefix("(") || trimmed.contains(" ") {
            return output
        }

        let uppercased = trimmed.uppercased()
        let modifierMap: [(prefix: String, keys: String)] = [
            ("M-S-", "lmet lsft"),
            ("C-S-", "lctl lsft"),
            ("A-S-", "lalt lsft"),
            ("M-", "lmet"),
            ("A-", "lalt"),
            ("C-", "lctl"),
            ("S-", "lsft")
        ]

        guard let (prefix, keys) = modifierMap.first(where: { uppercased.hasPrefix($0.prefix) }) else {
            return output
        }

        let baseKey = String(trimmed.dropFirst(prefix.count))
        let kanataKey = KanataKeyConverter.convertToKanataKey(baseKey)
        return "(multi \(keys) \(kanataKey))"
    }

    /// Convert a single key (possibly with modifiers) to fork-compatible format
    /// e.g., "M-right" -> "(multi lmet right)", "pgup" -> "pgup"
    /// Note: Inside fork actions (not inside macro), modifier prefixes must be (multi ...)
    static func convertSingleKeyToForkFormat(_ key: String) -> String {
        // Map modifier prefixes to their key names
        let modifierMap: [(prefix: String, key: String)] = [
            ("M-S-", "lmet lsft"), // Meta+Shift
            ("C-S-", "lctl lsft"), // Ctrl+Shift
            ("A-S-", "lalt lsft"), // Alt+Shift
            ("M-", "lmet"), // Meta/Command
            ("A-", "lalt"), // Alt/Option
            ("C-", "lctl"), // Control
            ("S-", "lsft") // Shift
        ]

        var remainingKey = key
        var modifiers: [String] = []

        // Extract modifier prefixes (e.g. "C-", "M-", "C-S-"). Note: these
        // are *prefixes* (the notation markers), not the lowered-case key
        // names. A previous implementation mistakenly matched against the
        // key-name values and therefore never expanded anything.
        let uppercasedKey = remainingKey.uppercased()
        if let (prefix, modKey) = modifierMap.first(where: { uppercasedKey.hasPrefix($0.prefix) }) {
            modifiers.append(contentsOf: modKey.split(separator: " ").map(String.init))
            remainingKey = String(remainingKey.dropFirst(prefix.count))
        }

        if modifiers.isEmpty {
            // No modifiers - return as-is (convert to kanata key format)
            return KanataKeyConverter.convertToKanataKey(remainingKey)
        }

        // Has modifiers - wrap in (multi ...)
        let baseKey = KanataKeyConverter.convertToKanataKey(remainingKey)
        return "(multi \(modifiers.joined(separator: " ")) \(baseKey))"
    }
}
