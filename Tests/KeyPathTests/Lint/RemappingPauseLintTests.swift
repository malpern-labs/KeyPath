import Foundation
import XCTest

/// Code that stops remapping for a while has to turn it back on, however it ends. An update or an
/// uninstall that stopped partway once left it off. Everything here says who turns it back on.
/// This is a reminder, not proof: it cannot tell whether the reason is true, and it does not see a
/// path inside the coordinator that gives up early. `turnOff` is for a person's own choice.
final class RemappingPauseLintTests: XCTestCase {
    private static let pauses: [String: (count: Int, reason: String)] = [
        "Sources/KeyPathAppKit/App.swift": (3, "Quit: the hold turns it back on if Quit is called off"),
        "Sources/KeyPathAppKit/Core/CompositionRoot.swift": (2, "an update: the hold turns it back on if it is abandoned"),
        "Sources/KeyPathAppKit/Managers/RuntimeCoordinator.swift": (3, "recording a key resumes it; the app is quitting; passes a request on"),
        "Sources/KeyPathAppKit/Managers/ServiceLifecycleCoordinator.swift": (1, "a person turned it off"),
        "Sources/KeyPathAppKit/UI/Rules/HomeRowPractice.swift": (1, "the practice resumes it when it ends"),
        "Sources/KeyPathAppKit/UI/ViewModels/KanataViewModel.swift": (1, "passes a request on"),
        "Sources/KeyPathAppKit/WizardProtocolConformances.swift": (3, "Uninstall: the hold turns it back on if nothing was removed"),
    ]

    func testEveryPauseSaysWhoTurnsRemappingBackOn() throws {
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [
            #"(?<!func )(?<![`/])\bstopKanata\(reason"#, #"\.set(Update|Termination)PreparationActive\("#,
        ])
        let found = Dictionary(grouping: lines) { String($0.prefix { $0 != ":" }) }
        for file in Set(found.keys).union(Self.pauses.keys).sorted() {
            XCTAssertEqual(found[file]?.count ?? 0, Self.pauses[file]?.count ?? 0,
                           "\(file) stops remapping. Say here who turns it back on: \(found[file] ?? [])")
        }
    }
}
