import AppKit
import CoreGraphics
import Foundation

/// The app macOS names as holding Secure Input.
struct SecureInputApp: Equatable {
    let bundleID: String?
    let name: String?

    /// System processes ask for passwords on behalf of macOS; their own names mean nothing to people.
    private static let systemBundleIDs: Set<String> = [
        "com.apple.SecurityAgent", "com.apple.loginwindow", "com.apple.LocalAuthentication.UIAgent"
    ]
    private static let secureKeyboardEntryBundleIDs: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2"]

    /// Nil when nothing holds Secure Input or the holder is not an app macOS can name.
    static func current(in session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]) -> SecureInputApp? {
        guard let pid = (session?["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, pid > 0,
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return SecureInputApp(bundleID: app.bundleIdentifier, name: app.localizedName)
    }

    var displayName: String? {
        bundleID.map(Self.systemBundleIDs.contains) == true ? nil : name
    }

    /// Terminal and iTerm2 can hold Secure Input all day through a menu setting.
    var hasSecureKeyboardEntryMenu: Bool {
        bundleID.map(Self.secureKeyboardEntryBundleIDs.contains) == true
    }
}

/// Decides what to show while macOS Secure Input pauses remapping. No clocks,
/// windows or defaults, so the rules can be tested directly.
struct SecureInputNoticePolicy {
    struct Moment {
        var now: Date
        var pausedSince: Date
        var screenLocked = false
        /// Accessibility frame of the focused password field, when one can be found.
        var field: CGRect?
        /// Whether the badge can be placed beside the field; one that can't be seen isn't counted.
        var fieldIsVisible = true
        var app: SecureInputApp?
        var alwaysShow = false
        var usesAlternativeLayout = false
    }

    enum Notice: Equatable {
        case none
        case badge
        case message(SecureInputApp?)
    }

    static let introductoryBadges = 3
    static let badgeDuration: TimeInterval = 5
    static let messageDelay: TimeInterval = 10
    /// A form with several password fields counts once.
    static let sameVisit: TimeInterval = 60

    private(set) var badgesShown: Int
    private var pausedSince: Date?
    private var badgeStarted: Date?
    private var badgeAllowed = false
    private var lastCounted: Date?
    private var lastFieldSeen: Date?
    private var dismissed: [SecureInputApp?] = []

    init(badgesShown: Int) {
        self.badgesShown = badgesShown
    }

    mutating func notice(for moment: Moment) -> Notice {
        if pausedSince != moment.pausedSince {
            pausedSince = moment.pausedSince
            badgeStarted = nil
            lastFieldSeen = nil
        }
        guard !moment.screenLocked else { return .none }

        if moment.field != nil {
            lastFieldSeen = moment.now
            guard moment.fieldIsVisible else { return .none }
            if badgeStarted == nil {
                badgeStarted = moment.now
                let sameVisit = lastCounted.map { moment.now.timeIntervalSince($0) < Self.sameVisit } ?? false
                badgeAllowed = moment.alwaysShow || moment.usesAlternativeLayout || sameVisit
                    || badgesShown < Self.introductoryBadges
                if badgeAllowed, !sameVisit {
                    badgesShown = min(badgesShown + 1, Self.introductoryBadges)
                    lastCounted = moment.now
                }
            }
            guard badgeAllowed, let badgeStarted,
                  moment.now.timeIntervalSince(badgeStarted) < Self.badgeDuration else { return .none }
            return .badge
        }

        let blockedSince = max(moment.pausedSince, lastFieldSeen ?? .distantPast)
        guard moment.now.timeIntervalSince(blockedSince) >= Self.messageDelay,
              !dismissed.contains(moment.app) else { return .none }
        return .message(moment.app)
    }

    /// Closing the message keeps it away for that app until KeyPath restarts.
    mutating func dismissMessage(for app: SecureInputApp?) {
        if !dismissed.contains(app) { dismissed.append(app) }
    }
}

enum SecureInputBadgePlacement {
    static let gap: CGFloat = 8

    /// To the right of the field, else above it, else below. Browsers open their
    /// password suggestions below the field, so that spot is the last choice.
    static func frame(beside field: CGRect, badge: CGSize, visibleScreens: [CGRect], primaryScreenTop: CGFloat) -> CGRect? {
        guard field.height > 0, [field.minX, field.minY, field.width, field.height].allSatisfy(\.isFinite) else { return nil }
        // Accessibility measures from the top of the primary screen. AppKit measures from its bottom.
        let field = CGRect(x: field.minX, y: primaryScreenTop - field.maxY, width: field.width, height: field.height)
        guard let screen = visibleScreens.first(where: { $0.contains(CGPoint(x: field.midX, y: field.midY)) }),
              badge.width <= screen.width else { return nil }
        let x = min(max(field.minX, screen.minX), screen.maxX - badge.width)
        return [
            CGPoint(x: field.maxX + gap, y: field.midY - badge.height / 2),
            CGPoint(x: x, y: field.maxY + gap),
            CGPoint(x: x, y: field.minY - gap - badge.height)
        ]
        .map { CGRect(origin: $0, size: badge) }
        .first(where: screen.contains)
    }
}
