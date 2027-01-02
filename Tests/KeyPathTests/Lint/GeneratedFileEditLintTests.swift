import XCTest

/// Simple Key Mappings kept its rules in the generated `keypath.kbd`. The engine refused every one of
/// them, and the next saved rule would have written the file again without it. Save a rule instead.
final class GeneratedFileEditLintTests: XCTestCase {
    func testOnlyTheSaveCoordinatorUsesTheRawSaves() throws {
        try LintScanner.assertNone(
            [#"\b(editConfiguration|saveGeneratedConfig|writeConfigurationContent)\b"#], in: ["Sources"],
            except: ["Sources/KeyPathAppKit/Managers/SaveCoordinator.swift", "Sources/KeyPathRulesCore/ConfigurationService.swift"],
            planted: ["try await saveCoordinator.saveGeneratedConfig(content)"],
            "Save a rule, and let KeyPath write the file from it."
        )
    }

    /// A new way to write the file needs none of those names, so count every line that writes text to any
    /// file. This finds the usual calls, not every one. Before adding to the list, check what the line writes.
    func testEveryLineThatWritesATextFileIsKnown() throws {
        let known = [
            "AppConfigGenerator+IncludeFile.swift": 1,
            "CompletionsCommand.swift": 1,
            "ConfigBackupManager.swift": 2, // a backup, and putting one back
            "ConfigurationService.swift": 2, // the generated file, from rules
            "HomeRowTuning.swift": 1,
            "KanataConfigMigrationService.swift": 2, // adds the include line, and moves an old file
            "SaveCoordinator.swift": 1, // the safe file, when nothing else can be saved
            "SessionUninstallCoordinator.swift": 1,
            "SimulatorService.swift": 1,
            "StuckKeyRecoveryService.swift": 1
        ]
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [
            #"\bwrite\s*\((to|toFile):.*encoding:|\bwrite\s*\(toFile:"#
        ])
        let found = Dictionary(grouping: lines) { line in
            line.components(separatedBy: ":")[0].components(separatedBy: "/").last ?? line
        }
        XCTAssertEqual(found.mapValues(\.count), known, lines.sorted().joined(separator: "\n"))
    }
}
