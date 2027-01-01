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

    @Test func badgeStaysFiveSecondsThenLeaves() {
        var policy = Policy(badgesShown: 0)
        #expect(policy.notice(for: moment(0, field: field)) == .badge)
        #expect(policy.notice(for: moment(4, field: field)) == .badge)
        #expect(policy.notice(for: moment(5, field: field)) == .none)
        #expect(policy.notice(for: moment(60, field: field)) == .none, "Sitting in a password field never becomes a message")
    }

    @Test func badgeStopsAfterThreeSeparateVisits() {
        var policy = Policy(badgesShown: 0)
        let notices = (0 ..< 4).map { visit -> Policy.Notice in
            let time = Double(visit) * 100
            return policy.notice(for: moment(time, pausedAt: time, field: field))
        }
        #expect(notices == [.badge, .badge, .badge, .none])
        #expect(policy.badgesShown == 3)
    }

    @Test func aBadgeWithNoRoomIsNotCounted() {
        var policy = Policy(badgesShown: 0)
        var hidden = moment(0, field: field)
        hidden.fieldIsVisible = false
        #expect(policy.notice(for: hidden) == .none)
        #expect(policy.badgesShown == 0)
        #expect(policy.notice(for: moment(30, field: field)) == .badge, "The five seconds start once it can be seen")
        #expect(policy.badgesShown == 1)
    }

    @Test func fieldsInOneFormCountOnce() {
        var policy = Policy(badgesShown: 2)
        #expect(policy.notice(for: moment(0, field: field)) == .badge)
        #expect(policy.notice(for: moment(8, pausedAt: 8, field: field)) == .badge)
        #expect(policy.badgesShown == 3)
        #expect(policy.notice(for: moment(90, pausedAt: 90, field: field)) == .none)
    }

    @Test func settingAndAlternativeLayoutsKeepTheBadge() {
        var policy = Policy(badgesShown: 3)
        #expect(policy.notice(for: moment(0, field: field)) == .none)
        #expect(policy.notice(for: moment(100, pausedAt: 100, field: field, always: true)) == .badge)
        #expect(policy.notice(for: moment(200, pausedAt: 200, field: field, alternative: true)) == .badge)
        #expect(policy.badgesShown == 3)
    }

    @Test func messageWaitsTenSecondsOutsidePasswordFields() {
        var policy = Policy(badgesShown: 0)
        #expect(policy.notice(for: moment(9.9, app: terminal)) == .none)
        #expect(policy.notice(for: moment(10, app: terminal)) == .message(terminal))
        #expect(policy.notice(for: moment(500, app: terminal)) == .message(terminal))
        #expect(policy.notice(for: moment(501, field: field, app: terminal)) == .badge)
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
        #expect(SecureInputMessage.explanation(for: terminal).contains("turn off Secure Keyboard Entry"))
        let vault = SecureInputApp(bundleID: "com.example.vault", name: "Vault")
        #expect(SecureInputMessage.explanation(for: vault).contains("Vault"))
        #expect(!SecureInputMessage.explanation(for: vault).contains("Secure Keyboard Entry"))
    }

    @Test func messageOffersANamedAppOnlyAsAPossibility() {
        for app in [terminal, SecureInputApp(bundleID: "com.example.vault", name: "Vault")] {
            let text = SecureInputMessage.explanation(for: app)
            #expect(text.hasPrefix("An app is protecting what you type"))
            #expect(text.contains("may be \(app.name ?? "")"))
            #expect(text.contains("in the background"))
        }
    }

    @Test func qwertyAndSystemAreNotAlternativeLayouts() {
        #expect(!SecureInputNoticeController.isAlternativeLayout(LogicalKeymap.qwertyUSId))
        #expect(!SecureInputNoticeController.isAlternativeLayout(LogicalKeymap.systemId))
        #expect(SecureInputNoticeController.isAlternativeLayout("colemak-dh"))
    }

    @Test func badgeSitsRightOfTheFieldThenAboveThenBelow() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 600)
        func place(_ field: CGRect) -> CGPoint? {
            SecureInputBadgePlacement.frame(beside: field, badge: CGSize(width: 300, height: 20),
                                            visibleScreens: [screen], primaryScreenTop: 600)?.origin
        }
        #expect(place(CGRect(x: 100, y: 200, width: 200, height: 40)) == CGPoint(x: 308, y: 370))
        #expect(place(CGRect(x: 600, y: 200, width: 200, height: 40)) == CGPoint(x: 600, y: 408))
        #expect(place(CGRect(x: 600, y: 0, width: 200, height: 40)) == CGPoint(x: 600, y: 532))
        #expect(place(CGRect(x: 1200, y: 200, width: 200, height: 40)) == nil)
    }
}
