import AppKit
import KeyPathCore
import KeyPathRulesCore

/// The one lively moment in the overlay: when a pack is turned on, the keys it
/// changes light once, so the person sees where their new keys are.
enum PackKeyGlow {
    /// How long the keys stay lit. With Reduce Motion they simply show and go, so
    /// they are held longer to be noticed without movement.
    static func duration(reduceMotion: Bool) -> Duration {
        reduceMotion ? .seconds(2) : .milliseconds(1200)
    }

    /// The packs that are on now and were not before. Nothing is new the first time
    /// the packs are read, or the overlay would light up each time KeyPath starts.
    static func newlyEnabled(_ collections: [RuleCollection], known: Set<UUID>?) -> [RuleCollection] {
        guard let known else { return [] }
        return collections.filter { $0.isEnabled && !known.contains($0.id) }
    }

    /// Keys light only while the overlay is showing; otherwise they wait for it.
    static func lightNow(waiting: Set<UInt16>, overlayShowing: Bool) -> (light: Set<UInt16>, waiting: Set<UInt16>) {
        overlayShowing ? (waiting, []) : ([], waiting)
    }

    /// The keys those packs change: every key they map, and the key that opens their layer.
    static func keyCodes(for collections: [RuleCollection]) -> Set<UInt16> {
        var inputs: [String] = []
        for collection in collections {
            inputs += KanataConfiguration.effectiveMappings(for: collection).map(\.input)
            if let activator = collection.momentaryActivator { inputs.append(activator.input) }
        }
        // A chord such as "lsft rsft" names more than one key.
        let names = inputs.flatMap { $0.split(separator: " ").map(String.init) }
        return Set(names.compactMap { KeyboardVisualizationViewModel.kanataNameToKeyCode($0) })
    }
}

extension KeyboardVisualizationViewModel {
    /// Lights the keys of any pack turned on since the packs were last read. The
    /// overlay hides while Settings is open, so keys of a pack turned on there
    /// wait, and light when the overlay comes back.
    func notePacks(_ collections: [RuleCollection]) {
        let new = PackKeyGlow.newlyEnabled(collections, known: knownEnabledPackIDs)
        knownEnabledPackIDs = Set(collections.filter(\.isEnabled).map(\.id))
        let (keys, waiting) = PackKeyGlow.lightNow(
            waiting: packKeyCodesWaiting.union(PackKeyGlow.keyCodes(for: new)),
            overlayShowing: isCapturing
        )
        packKeyCodesWaiting = waiting
        AppLogger.shared.debug("✨ [PackGlow] new=\(new.map(\.name)) light=\(keys.count) waiting=\(waiting.count)")
        guard !keys.isEmpty else { return }
        packGlowTask?.cancel()
        packGlowTask = Task { @MainActor [weak self] in
            // Let the overlay finish coming back, as it does when Settings closes.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            // An overlay that has faded for idleness comes back to show it.
            self?.noteInteraction()
            self?.packLitKeyCodes = keys
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            try? await Task.sleep(for: PackKeyGlow.duration(reduceMotion: reduceMotion))
            guard !Task.isCancelled else { return }
            self?.packLitKeyCodes = []
        }
    }
}
