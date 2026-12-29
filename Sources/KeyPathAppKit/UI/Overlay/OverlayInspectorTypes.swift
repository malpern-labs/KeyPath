import SwiftUI

/// Slide-over panels that can appear in the drawer
enum DrawerPanel {
    case launcherSettings // Launcher activation mode and setup

    var title: String {
        switch self {
        case .launcherSettings: String(localized: "Launcher Settings")
        }
    }
}

enum InspectorSection: String, CaseIterable {
    case mapper
    case customRules // Only shown when custom rules exist
    case history
    case keyboard
    case layout
    case keycaps
    case sounds
    case launchers
    case devices
}

extension InspectorSection {
    static func opening(
        requested: Self?, mapperAvailable: Bool, hasCustomRules: Bool,
        launcherEnabled: Bool = false, returningFromSettings: Bool = false
    ) -> Self {
        switch requested {
        case .mapper where !mapperAvailable, .customRules where !hasCustomRules,
             .launchers where !launcherEnabled, nil:
            break
        case let section?:
            return section
        }
        if !mapperAvailable {
            if hasCustomRules { return .customRules }
            return launcherEnabled ? .launchers : .keyboard
        }
        return hasCustomRules && !returningFromSettings ? .customRules : .mapper
    }

    var isSettingsShelf: Bool {
        switch self {
        case .keycaps, .sounds, .keyboard, .layout, .devices:
            true
        case .mapper, .customRules, .launchers, .history:
            false
        }
    }
}
