import Foundation
import XCTest

/// One key has several names ("ret", "enter"). Comparing a saved key by its spelling misses the
/// same key under another name. Use `CustomRule.isForKey`, `AppKeyOverride.isForKey` or
/// `KanataKeyConverter.isSameKey`.
///
/// This finds the usual spellings of the mistake, not every possible one.
final class KeyNameComparisonLintTests: XCTestCase {
    private static let patterns = [
        #"\b(input|inputKey)\.(lowercased\(\)|caseInsensitiveCompare)"#,
        #"(\.input|\.inputKey) == "#
    ]

    /// How many lines each file may have, and why they are safe. Lower the count when one goes.
    private static let allowed: [String: (count: Int, reason: String)] = [
        "Sources/KeyPathAppKit/Services/LayerMapping/LayerKeyMapper+Collections.swift": (1, "KeyPath's own Mission Control keys"),
        "Sources/KeyPathAppKit/Services/LayerMapping/LayerKeyMapper+Simulation.swift": (1, "lists every name of Space"),
        "Sources/KeyPathAppKit/Services/LayerMapping/LayerMappingBuilder.swift": (1, "hyper is not a key"),
        "Sources/KeyPathAppKit/UI/ContextHUD/ContextHUDViewModel.swift": (4, "KeyPath's own collections"),
        "Sources/KeyPathAppKit/UI/Gallery/PackDetailView.swift": (2, "KeyPath's own packs and pickers"),
        "Sources/KeyPathAppKit/UI/KeyboardTransforms/AnimatedKeyboardTransformGrid.swift": (3, "KeyPath's own presets"),
        "Sources/KeyPathAppKit/UI/KeyboardTransforms/NumpadTransformGrid.swift": (1, "KeyPath's own presets"),
        "Sources/KeyPathAppKit/UI/Mapper/MapperViewModel+AppKeymapIntegration.swift": (1, "the name to save, not a comparison"),
        "Sources/KeyPathAppKit/UI/Overlay/LiveKeyboardOverlayController+KeyClickHandling.swift": (3, "on-screen keyboard names"),
        "Sources/KeyPathAppKit/UI/Overlay/LiveKeyboardOverlayView.swift": (2, "hyper is not a key; the other name goes to a lookup that knows them all"),
        "Sources/KeyPathAppKit/UI/Pickers/LayerPresetPickerContent.swift": (1, "KeyPath's own presets"),
        "Sources/KeyPathAppKit/UI/Settings/SessionCapsSettingsSection.swift": (3, "lists the usual names of Caps Lock"),
        "Sources/KeyPathAppKit/UI/Vim/VimLayerReference.swift": (2, "KeyPath's own Vim keys"),
        "Sources/KeyPathAppKit/UI/Vim/VimLayerReferenceView.swift": (2, "KeyPath's own Vim keys"),
        "Sources/KeyPathRulesCore/AdmissionEngine.swift": (1, "hyper is not a key"),
        "Sources/KeyPathRulesCore/AppConfigGenerator.swift": (1, "names an alias in the app rules file"),
        "Sources/KeyPathRulesCore/CapsWord.swift": (1, "one of KeyPath's own shortcuts"),
        "Sources/KeyPathRulesCore/ConfigurationService.swift": (1, "must match the alias in the app rules file"),
        "Sources/KeyPathRulesCore/KanataConfiguration+BlockBuilders.swift": (3, "hyper is not a key"),
        "Sources/KeyPathRulesCore/KeyAnswer.swift": (1, "hyper is not a key"),
        "Sources/KeyPathRulesCore/KarabinerConverterService.swift": (1, "both names come from one conversion"),
        "Sources/KeyPathRulesCore/RuleBook.swift": (1, "chooses between two names of one key"),
        "Sources/KeyPathRulesCore/RuleCollectionCatalog.swift": (1, "asks whether a saved picker still has KeyPath's own key")
    ]

    func testSavedKeysAreNotComparedBySpelling() throws {
        let lines = try LintScanner.matchingLines(under: LintScanner.path("Sources"), patterns: Self.patterns)
        let found = Dictionary(grouping: lines) { String($0.prefix { $0 != ":" }) }
        for file in Set(found.keys).union(Self.allowed.keys).sorted() {
            XCTAssertEqual(
                found[file]?.count ?? 0, Self.allowed[file]?.count ?? 0,
                "\(file) compares keys by spelling. Use isForKey or isSameKey.\n\(found[file]?.joined(separator: "\n") ?? "")"
            )
        }
    }
}
