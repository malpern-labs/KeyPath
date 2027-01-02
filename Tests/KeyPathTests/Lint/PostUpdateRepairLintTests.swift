import Foundation
@preconcurrency import XCTest

/// Guards Phase 1 Workstream 3's post-update repair boundary.
///
/// Sparkle relaunch callbacks are detection/surfacing hooks, not user repair
/// gestures. After an update, KeyPath may inspect system state and refresh the
/// status UI, but it must not run `InstallerEngine.run(intent: .repair)` or
/// `runSingleAction` automatically. Users start repair explicitly from the
/// normal status/wizard/CLI surfaces.
final class PostUpdateRepairLintTests: XCTestCase {
    func testSparkleWaitsForRuntimeShutdownBeforeInstallingUpdate() throws {
        let updateService = LintScanner.path("Sources/KeyPathAppKit/Services/UpdateService.swift")
        let contents = try String(contentsOf: updateService, encoding: .utf8)

        guard let postponementBody = extractFunctionBody(
            containing: "shouldPostponeRelaunchForUpdate item",
            from: contents
        ), let preparationBody = extractFunctionBody(
            containing: "private func prepareForUpdate(version:",
            from: contents
        ), let willInstallBody = extractFunctionBody(
            containing: "willInstallUpdate item",
            from: contents
        ) else {
            return
        }

        XCTAssertTrue(postponementBody.contains("await postponeInstallation(version: version, handler: handler)"))
        XCTAssertTrue(postponementBody.contains("return true"))
        XCTAssertTrue(preparationBody.contains("await stopRuntime()"))
        LintScanner.assertNone(
            [#"run\(intent: \.repair"#], inText: preparationBody,
            planted: ["await InstallerEngine().run(intent: .repair)"], "Stop remapping, and repair nothing."
        )
        LintScanner.assertNone(
            ["prepareForUpdate"], inText: willInstallBody, planted: ["await prepareForUpdate(version: version)"],
            "Sparkle does not await willInstallUpdate; preparation must happen in its postponement callback."
        )
    }

    func testPostUpdateFinalizeDoesNotRunAutomaticRepair() throws {
        let body = try LintScanner.functionBody(
            named: "finalizeUpdate", in: LintScanner.path("Sources/KeyPathAppKit/Services/UpdateService.swift")
        )
        LintScanner.assertNone(
            [#"run\s*\(\s*intent:\s*\.repair"#, #"runSingleAction\s*\("#], inText: body,
            planted: ["await InstallerEngine().run(intent: .repair)", "await engine.runSingleAction(.startService)"],
            "After an update, show what is wrong and let the person start the repair."
        )
    }
}

private func extractFunctionBody(
    containing signatureFragment: String,
    from contents: String,
    file: StaticString = #filePath,
    line: UInt = #line
) -> String? {
    guard let signatureRange = contents.range(of: signatureFragment) else {
        XCTFail("Could not find function containing \(signatureFragment)", file: file, line: line)
        return nil
    }
    guard let openBrace = contents[signatureRange.lowerBound...].firstIndex(of: "{") else {
        XCTFail("Could not find opening brace for \(signatureFragment)", file: file, line: line)
        return nil
    }

    var depth = 0
    var cursor = openBrace
    while cursor < contents.endIndex {
        let char = contents[cursor]
        if char == "{" {
            depth += 1
        } else if char == "}" {
            depth -= 1
            if depth == 0 {
                let bodyStart = contents.index(after: openBrace)
                return String(contents[bodyStart ..< cursor])
            }
        }
        cursor = contents.index(after: cursor)
    }

    XCTFail("Could not find closing brace for \(signatureFragment)", file: file, line: line)
    return nil
}
