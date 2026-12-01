import Foundation

/// User-visible naming for the permission APIs and TCC call "Accessibility".
/// macOS renames this pane between releases: "Device Control and Data Access"
/// in 27.0, "System & App Protection Override" in the 27.3 betas. The name is
/// read from System Settings' own string table, so it follows the running
/// system and its language. This does not change AX APIs, TCC identifiers,
/// readiness policy, or the System Settings deep link.
public struct AccessibilityPermissionPresentation: Sendable {
    public static let current = Self(systemPaneName: SystemSettingsPaneName.lookup(key: "ACCESSIBILITY"))

    public let name: String
    public let openButtonTitle = String(localized: "Open Settings")

    public init(systemPaneName: String? = nil) {
        name = systemPaneName ?? String(localized: "Device Control and Data Access", comment: "macOS System Settings privacy pane name (Accessibility); use Apple's localized pane name")
    }

    public func displayName(for canonicalPermission: String) -> String {
        switch canonicalPermission {
        case "Accessibility": name
        case "Accessibility / effective input access": String(localized: "\(name) / effective input access")
        default: canonicalPermission
        }
    }

    public var settingsPath: String {
        String(localized: "System Settings > Privacy & Security > \(name)")
    }

    public var enableTitle: String {
        String(localized: "Enable \(name)")
    }

    public var enabledTitle: String {
        String(localized: "\(name) enabled")
    }

    public var openTitle: String {
        String(localized: "Open \(name)")
    }

    public var turnOnInstruction: String {
        String(localized: "Turn on KeyPath under \(name).")
    }

    public var grantInstruction: String {
        String(localized: "Open KeyPath.app and grant \(name) in \(settingsPath)")
    }
}

/// Reads a privacy pane's name from System Settings' Privacy & Security string
/// table, in the language KeyPath's own interface uses, so the name matches the
/// sentence around it. Returns nil when the table or key is missing,
/// so callers keep their built-in name.
public enum SystemSettingsPaneName {
    public static let defaultTable = URL(fileURLWithPath:
        "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/Resources/Localizable.loctable")

    public static func lookup(
        key: String,
        table: URL = defaultTable,
        preferredLanguages: [String] = Bundle.main.preferredLocalizations
    ) -> String? {
        guard let data = try? Data(contentsOf: table),
              let languages = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let available = languages.keys.filter { $0 != "LocProvenance" }
        let chosen = Bundle.preferredLocalizations(from: Array(available), forPreferences: preferredLanguages)
        for language in chosen + ["en"] {
            if let value = (languages[language] as? [String: Any])?[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }
}
