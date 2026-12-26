import CoreGraphics
import Foundation
@testable import KeyPathAppKit
import Testing

struct SecureInputNoticePolicyTests {
    typealias Policy = SecureInputNoticePolicy
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let field = CGRect(x: 100, y: 200, width: 180, height: 22)
    private let terminal = SecureInputApp(bundleID: "com.apple.Terminal", name: "Terminal")

    private func moment(_ seconds: TimeInterval, pausedAt: TimeInterval = 0, field: CGRect? = nil, app: SecureInputApp? = nil,
                        locked: Bool = false, always: Bool = false, alternative: Bool = false) -> Policy.Moment
    {
        .init(now: start.addingTimeInterval(seconds), pausedSince: start.addingTimeInterval(pausedAt), screenLocked: locked,
              field: field, app: app, alwaysShow: always, usesAlternativeLayout: alternative)
    }

    @Test func badgeFollowsTheFieldThenLeaves() {
        var policy = Policy(badgesShown: 0)
        #expect(policy.notice(for: moment(0, field: field)) == .badge(field))
        let moved = field.offsetBy(dx: 0, dy: 40)
        #expect(policy.notice(for: moment(4, field: moved)) == .badge(moved))
        #expect(policy.notice(for: moment(5, field: field)) == .none)
        #expect(policy.notice(for: moment(60, field: field)) == .none, "Sitting in a password field never becomes a message")
    }

    @Test func badgeStopsAfterThreeSeparateVisits() {
        var policy = Policy(badgesShown: 0)
        let notices = (0 ..< 4).map { visit -> Policy.Notice in
            let time = Double(visit) * 100
            return policy.notice(for: moment(time, pausedAt: time, field: field))
        }
        #expect(notices == [.badge(field), .badge(field), .badge(field), .none])
        #expect(policy.badgesShown == 3)
    }

    @Test func fieldsInOneFormCountOnce() {
        var policy = Policy(badgesShown: 2)
        #expect(policy.notice(for: moment(0, field: field)) == .badge(field))
        #expect(policy.notice(for: moment(8, pausedAt: 8, field: field)) == .badge(field))
        #expect(policy.badgesShown == 3)
        #expect(policy.notice(for: moment(90, pausedAt: 90, field: field)) == .none)
    }

    @Test func settingAndAlternativeLayoutsKeepTheBadge() {
        var policy = Policy(badgesShown: 3)
        #expect(policy.notice(for: moment(0, field: field)) == .none)
        #expect(policy.notice(for: moment(100, pausedAt: 100, field: field, always: true)) == .badge(field))
        #expect(policy.notice(for: moment(200, pausedAt: 200, field: field, alternative: true)) == .badge(field))
        #expect(policy.badgesShown == 3)
    }

    @Test func messageWaitsTenSecondsOutsidePasswordFields() {
        var policy = Policy(badgesShown: 0)
        #expect(policy.notice(for: moment(9.9, app: terminal)) == .none)
        #expect(policy.notice(for: moment(10, app: terminal)) == .message(terminal))
        #expect(policy.notice(for: moment(500, app: terminal)) == .message(terminal))
        #expect(policy.notice(for: moment(501, field: field, app: terminal)) == .badge(field))
        #expect(policy.notice(for: moment(505, app: terminal)) == .none, "The wait starts again after leaving a password field")
        #expect(policy.notice(for: moment(511, app: terminal)) == .message(terminal))
    }

    @Test func closingTheMessageSilencesOnlyThatApp() {
        var policy = Policy(badgesShown: 0)
        policy.dismissMessage(for: terminal)
        #expect(policy.notice(for: moment(20, app: terminal)) == .none)
        #expect(policy.notice(for: moment(120, pausedAt: 100, app: terminal)) == .none)
        #expect(policy.notice(for: moment(121, pausedAt: 100, app: nil)) == .message(nil))
    }

    @Test func nothingShowsOverTheLockScreen() {
        var policy = Policy(badgesShown: 0)
        #expect(policy.notice(for: moment(20, field: field, locked: true)) == .none)
        #expect(policy.notice(for: moment(20, locked: true)) == .none)
        #expect(policy.badgesShown == 0)
    }

    @Test func messageNamesAppsButNotSystemProcesses() {
        let agent = SecureInputApp(bundleID: "com.apple.SecurityAgent", name: "SecurityAgent")
        #expect(!SecureInputMessage.explanation(for: agent).contains("SecurityAgent"))
        #expect(SecureInputMessage.explanation(for: agent) == SecureInputMessage.explanation(for: nil))
        #expect(SecureInputMessage.explanation(for: terminal).contains("Secure Keyboard Entry"))
        let vault = SecureInputApp(bundleID: "com.example.vault", name: "Vault")
        #expect(SecureInputMessage.explanation(for: vault).contains("Vault"))
        #expect(!SecureInputMessage.explanation(for: vault).contains("Secure Keyboard Entry"))
    }

    @Test func qwertyAndSystemAreNotAlternativeLayouts() {
        #expect(!SecureInputNoticeController.isAlternativeLayout(LogicalKeymap.qwertyUSId))
        #expect(!SecureInputNoticeController.isAlternativeLayout(LogicalKeymap.systemId))
        #expect(SecureInputNoticeController.isAlternativeLayout("colemak-dh"))
    }
}
