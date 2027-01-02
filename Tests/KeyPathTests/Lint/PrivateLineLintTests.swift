import Foundation
import XCTest

/// Changes wait their turn in `ConfigurationOperationGate`. A screen with a line of its own holds a
/// change back before it gets there, so one made later elsewhere goes first. That turned a pack back
/// on after it was switched off. So every wait for another task is listed: a line of its own says what
/// it checks once its change has its turn, and the others say what they wait for instead.
/// It does not see a line made of a stream.
final class PrivateLineLintTests: XCTestCase {
    private static let waits: [String: (count: Int, reason: String)] = [
        // Lines
        "Sources/KeyPathAppKit/Services/ActionDispatcher.swift": (1, "a virtual key is sent after the one before it, so a release follows its press; saves no rules"),
        "Sources/KeyPathAppKit/Services/WindowManagers/WindowManagerMenuService.swift": (3, "asks another app, and waits for its own reading; saves no rules"),
        "Sources/KeyPathAppKit/UI/Gallery/PackEditQueue.swift": (1, "an option is saved only while the pack is still on"),
        "Sources/KeyPathAppKit/UI/Mapper/MapperViewModel.swift": (1, "a removal gives way to a newer save of the same key in the same editor; one made elsewhere meanwhile is removed too"),
        "Sources/KeyPathAppKit/UI/Overlay/LauncherStore.swift": (1, "edits the shortcuts as they are at its turn"),
        // Waits that order no change
        "Sources/KeyPathAppKit/App.swift": (2, "starting remapping, before the app is shown or quits"),
        "Sources/KeyPathAppKit/Core/SMAppServiceStatusProvider.swift": (2, "one question to macOS for everyone who asks"),
        "Sources/KeyPathAppKit/Services/Configuration/ConfigFileWatcher.swift": (1, "for tests"),
        "Sources/KeyPathAppKit/Services/Configuration/RequestedReload.swift": (2, "the reload it asked for"),
        "Sources/KeyPathAppKit/Services/Kanata/EngineReloadSingleFlight.swift": (2, "one reload for everyone who asks"),
        "Sources/KeyPathAppKit/Services/MainAppStateController.swift": (2, "one look at the state for everyone who asks"),
        "Sources/KeyPathAppKit/Services/Networking/FaviconFetcher.swift": (2, "one download for everyone who asks"),
        "Sources/KeyPathAppKit/UI/Gallery/PackDetailWindowController.swift": (3, "what gone pages still put back, before quitting"),
        "Sources/KeyPathAppKit/UI/Overlay/OverlayMapperSection+AppMappingIndicators.swift": (1, "the removal, before its sound"),
        "Sources/KeyPathAppKit/UI/Overlay/QMKImport.swift": (1, "its own import"),
        "Sources/KeyPathAppKit/UI/Rules/RuleQuestionWindow.swift": (1, "a person's answer, inside the change that asks"),
        "Sources/KeyPathAppKit/Utilities/LaunchSplashSequence.swift": (3, "the picture at launch"),
        "Sources/KeyPathCore/OperationTimeout.swift": (1, "the work it has just cancelled"),
        "Sources/KeyPathPermissions/PermissionOracle.swift": (2, "one look at the permissions for everyone who asks"),
        "Sources/KeyPathRulesCore/ConfigurationService.swift": (2, "tells everyone about a saved change, inside the operation")
    ]

    func testEveryPrivateLineSaysWhatItChecksAtItsTurn() throws {
        let found = try Dictionary(grouping: LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: [
            #"\bawait [\w.]+\??\.(value|result)\b(?!\()"#, #"waitingFor\w*\.append\("#
        ])) { String($0.prefix { $0 != ":" }) }
        for file in Set(found.keys).union(Self.waits.keys).sorted() {
            XCTAssertEqual(found[file]?.count ?? 0, Self.waits[file]?.count ?? 0,
                           "\(file) waits for another task. Let ConfigurationOperationGate order a change, or say here what this waits for.\n\(found[file]?.joined(separator: "\n") ?? "")")
        }
    }
}
