import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// Everything about the keyboard that decides what its keys show. One of
/// these works out each key's `OverlayKeyFace`, so the SwiftUI keycaps and the
/// Metal keyboard start from the same answer.
struct OverlayKeyFaceSource {
    var layout: PhysicalLayout
    var keymap: LogicalKeymap
    var includeKeymapPunctuation: Bool
    var layerKeyMap: [UInt16: LayerKeyInfo] = [:]
    /// Launcher mappings: key name -> mapping
    var launcherMappings: [String: LauncherMapping] = [:]
    /// Colors and labels from the active system pack
    var zoneColors: [UInt16: Color] = [:]
    var zoneSubtitles: [UInt16: String] = [:]
    var emphasizedKeyCodes: Set<UInt16> = []
    var oneShotKeyCodes: Set<UInt16> = []
    var capsWordKeyCodes: Set<UInt16> = []
    var tapHoldIdleLabels: [UInt16: String] = [:]
    /// Icons set by a rule (push-msg): key code -> symbol name
    var customIcons: [UInt16: String] = [:]
    var context = OverlayKeyFace.Context()
    /// The symbol for a system action, by its identifier.
    var systemActionSymbol: (String) -> String? = { _ in nil }

    func baseLabel(for key: PhysicalKey) -> String {
        keymap.displayLabel(for: key, includeExtraKeys: includeKeymapPunctuation)
    }

    func face(for key: PhysicalKey) -> OverlayKeyFace {
        let baseLabel = baseLabel(for: key)
        let info = layerKeyMap[key.keyCode]?.shown
        let homeRowModSubtitle = OverlayKeyFace.homeRowModSubtitle(for: info, key: key, context: context)

        // Look up the launcher mapping by kanata name first (handles special keys
        // like enter/rightshift whose display labels differ from their mapping keys),
        // then by display label for standard letter/number/punctuation keys.
        let kanataName = OverlayKeyboardView.keyCodeToKanataName(key.keyCode).lowercased()

        return OverlayKeyFace(
            key: key,
            baseLabel: baseLabel,
            info: info,
            launcherMapping: launcherMappings[kanataName] ?? launcherMappings[baseLabel.lowercased()],
            zoneColor: homeRowModSubtitle == nil
                ? zoneColors[key.keyCode]
                : KeycapSymbols.collectionColor(for: RuleCollectionIdentifier.homeRowMods),
            zoneSubtitle: homeRowModSubtitle ?? zoneSubtitles[key.keyCode],
            tapHoldIdleLabel: tapHoldIdleLabels[key.keyCode],
            customIcon: customIcons[key.keyCode],
            systemActionSymbol: info?.systemActionIdentifier.flatMap(systemActionSymbol),
            highlight: OverlayKeyFace.Highlight(
                isCapsWordActive: capsWordKeyCodes.contains(key.keyCode),
                isOneShot: oneShotKeyCodes.contains(key.keyCode),
                isEmphasized: emphasizedKeyCodes.contains(key.keyCode)
            ),
            showScoopedHomeRow: layout.id == "kinesis-360",
            context: context
        )
    }
}
