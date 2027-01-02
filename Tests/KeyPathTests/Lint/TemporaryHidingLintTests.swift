import XCTest

/// The keyboard hides for a window through `hide(for:)` and comes back through `restore(after:)`.
/// The compiler keeps the record of who it is hidden for in one place. This checks the rest: that
/// each window gives back only its own hold, and that nothing else takes the keyboard off screen.
///
/// It also checks that KeyPath's windows come forward through `comeForwardForWindow()`, so that letting
/// go of the launcher leaves them in front. A window that opens without activating KeyPath is not seen.
///
/// It reads source lines, so it misses a window passed in a variable, a keyboard window kept under
/// another name, and a hold that is never given back. `OverlayHoldTests` covers the last for the
/// windows it opens.
final class TemporaryHidingLintTests: XCTestCase {
    private static let holders: [String: [String: Int]] = [
        "InstallationWizard/WizardWindowController.swift": ["hide setup": 1, "restore setup": 1],
        "UI/Gallery/PackDetailWindowController.swift": ["hide packPage": 1, "restore packPage": 1],
        "UI/Help/HelpWindowController.swift": ["hide help": 1, "restore help": 1],
        "UI/Overlay/LiveKeyboardOverlayController+AppSuppression.swift": ["hide otherApp": 1, "restore otherApp": 1],
        "UI/Overlay/LiveKeyboardOverlayController+Observers.swift": ["hide update": 1, "restore update": 1],
        "UI/Rules/FirstSuccessOnboardingWindowController.swift": ["hide tour": 1, "restore tour": 1],
        "UI/Settings/ResizableWindow.swift": ["hide settingsSheet": 1, "restore settingsSheet": 1],
        // Settings can close with its sheet still open.
        "UI/Settings/SettingsContainerView.swift": ["hide settings": 1, "restore settings": 1, "restore settingsSheet": 1]
    ]

    func testEachWindowGivesBackOnlyItsOwnHold() throws {
        let call = try NSRegularExpression(pattern: #"\b(hide\(for|restore\(after): \.(\w+)\)"#)
        let root = LintScanner.path("Sources/KeyPathAppKit")
        var found: [String: [String: Int]] = [:]
        for file in try LintScanner.swiftFiles(under: root) {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in call.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let verb = try source[XCTUnwrap(Range(match.range(at: 1), in: source))].prefix { $0 != "(" }
                let window = try source[XCTUnwrap(Range(match.range(at: 2), in: source))]
                let name = String(file.path.dropFirst(root.path.count + 1))
                found[name, default: [:]]["\(verb) \(window)", default: 0] += 1
            }
        }
        XCTAssertEqual(found, Self.holders, "Each window takes and gives back its own hold. Add a case to WindowInTheWay for a new one.")
    }

    private static let hidesTheWindow: [String: (count: Int, reason: String)] = [
        "LiveKeyboardOverlayController.swift": (7, "hideWindow, its use by isVisible, hide(for:) and a frame reset, and the tour's gate"),
        "LiveKeyboardOverlayController+LayerReveal.swift": (1, "a held layer ended"),
        "LiveKeyboardOverlayController+Observers.swift": (1, "the window is made again")
    ]

    func testNothingElseTakesTheKeyboardOffScreen() throws {
        let lines = try LintScanner.swiftFiles(under: LintScanner.path("Sources/KeyPathAppKit/UI/Overlay"))
            .filter { $0.lastPathComponent.hasPrefix("LiveKeyboardOverlayController") }
            .flatMap { file in
                try LintScanner.matchingLines(in: file, patterns: [#"\bwindow\??\.orderOut\("#, #"(?<!func )\bhideWindow\(\)"#])
                    .map { (file.lastPathComponent, $0) }
            }
        let found = Dictionary(grouping: lines, by: \.0)
        for file in Set(found.keys).union(Self.hidesTheWindow.keys).sorted() {
            XCTAssertEqual(found[file]?.count ?? 0, Self.hidesTheWindow[file]?.count ?? 0,
                           "\(file) hides the keyboard itself. Use hide(for:), or say why not here.\n\(found[file]?.map(\.1).joined(separator: "\n") ?? "")")
        }
    }

    /// Help turned the keyboard off and on with a flag of its own.
    func testNoWindowTurnsTheKeyboardOffItself() throws {
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources/KeyPathAppKit"), patterns: [#"\.isVisible = false\b"#])
        XCTAssertEqual(lines, [], "Use hide(for:) and restore(after:), or hideExplicitly() when the person closes it.")
    }

    private static let activates: [String: (count: Int, reason: String)] = [
        "App.swift": (4, "launch, the Dock icon, and Settings, which SettingsNavigationCoordinator notes"),
        "UI/Overlay/LiveKeyboardOverlayController+LauncherSession.swift": (1, "the one way forward"),
        "Services/UserNotificationService.swift": (1, "a button on a notification, which opens no window"),
        "Services/Permissions/PermissionRequestService.swift": (1, "a macOS permission question during setup, which has its own hold")
    ]

    func testEveryWindowTellsTheLauncherItHasTheFront() throws {
        let root = LintScanner.path("Sources/KeyPathAppKit")
        var found: [String: Int] = [:]
        for file in try LintScanner.swiftFiles(under: root) {
            let lines = try LintScanner.matchingLines(in: file, patterns: [#"\b(NSApp|NSApplication\.shared)\.activate\("#])
            if !lines.isEmpty { found[String(file.path.dropFirst(root.path.count + 1))] = lines.count }
        }
        XCTAssertEqual(found, Self.activates.mapValues(\.count), "Bring a KeyPath window forward with comeForwardForWindow().")
    }
}
