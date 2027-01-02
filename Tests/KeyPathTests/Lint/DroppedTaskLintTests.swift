import Foundation
import XCTest

/// A `Task` whose handle nobody keeps can't be cancelled or waited for, and its errors go nowhere. The ones left where
/// rules are saved and the engine runs were read one by one: sounds, notifications, launch, file events and restarts that
/// check they are still wanted. None makes a change that the person is waiting for.
final class DroppedTaskLintTests: XCTestCase {
    func testNoMoreTasksAreDroppedWhereRulesAreSavedOrTheEngineRuns() throws {
        let allowed = [
            "Sources/KeyPathRulesCore": 4, "Sources/KeyPathAppKit/Managers": 9, "Sources/KeyPathAppKit/Services/Packs": 0,
            "Sources/KeyPathAppKit/Services/RuleCollections": 3, "Sources/KeyPathAppKit/Services/Configuration": 2,
            "Sources/KeyPathAppKit/Services/RuntimeControl": 3
        ]
        let found = try LintScanner.matchingLines(
            under: LintScanner.path("Sources"), patterns: [#"^\s*(_ = )?Task(\.detached)?\s*(\(|\{|<)"#]
        )
        for (folder, count) in allowed {
            let here = found.filter { $0.contains(folder + "/") }
            XCTAssertEqual(here.count, count, """
            \(folder): keep the task's handle, or await the work. If there are fewer now, lower the number.
            \(here.joined(separator: "\n"))
            """)
        }
    }
}
