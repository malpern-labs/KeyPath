import Foundation
import XCTest

/// Remapping is paused through `ServiceLifecycleCoordinator.Pause`, which remembers that it was on.
/// Updates, Uninstall, home row practice and Caps Lock changes each once had to remember that
/// themselves, and some left it off. Stopping it any other way turns it off until someone starts it.
/// This is a reminder, not proof: it cannot tell whether a pause is ended, and it does not see a
/// path inside the coordinator that gives up early. `turnOff` is for a person's own choice.
final class RemappingPauseLintTests: XCTestCase {
    private static let stops: [String: (count: Int, reason: String)] = [
        "Sources/KeyPathAppKit/App.swift": (1, "inside the Quit pause"),
        "Sources/KeyPathAppKit/Core/CompositionRoot.swift": (1, "inside the update pause"),
        "Sources/KeyPathAppKit/Managers/RuntimeCoordinator.swift": (3, "nothing calls the recording pause; KeyPath is quitting; passes a request on"),
        "Sources/KeyPathAppKit/Managers/ServiceLifecycleCoordinator.swift": (2, "a person turned it off; inside the practice pause"),
        "Sources/KeyPathAppKit/UI/ViewModels/KanataViewModel.swift": (1, "passes a request on"),
        "Sources/KeyPathAppKit/WizardProtocolConformances.swift": (1, "inside the uninstall pause"),
    ]

    func testEveryStopIsInsideAPauseOrMeantToLast() throws {
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [
            #"(?<!func )(?<![`/])\bstopKanata\(reason"#,
        ])
        let found = Dictionary(grouping: lines) { String($0.prefix { $0 != ":" }) }
        for file in Set(found.keys).union(Self.stops.keys).sorted() {
            XCTAssertEqual(found[file]?.count ?? 0, Self.stops[file]?.count ?? 0,
                           "\(file) stops remapping. Pause it, or say here why it is meant to stay off: \(found[file] ?? [])")
        }
    }

    /// It was armed once, two seconds after launch, so access given later left it off.
    func testTheEmergencyStopIsArmedWheneverRemappingStarts() throws {
        let app = try String(contentsOf: LintScanner.path("Sources/KeyPathAppKit/App.swift"), encoding: .utf8)
        XCTAssertNotNil(app.range(of: #"onRemappingStarted = [^}]*startEmergencyMonitoringIfPermitted\(\)"#, options: .regularExpression))
    }
}
