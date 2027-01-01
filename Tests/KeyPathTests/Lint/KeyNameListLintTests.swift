import Foundation
import XCTest

/// `KeyNames` says what every key is called, its code and its symbol. Some thirty lists once did, and they
/// disagreed: a suggested name was typed out as letters, and a right-hand key was not found at all.
/// A list of names here is one of a few keys chosen for a purpose, or of another app's names. Anything that
/// turns one name, code or label of a key into another looks it up in `KeyNames`.
final class KeyNameListLintTests: XCTestCase {
    private static let names = """
    lmet rmet lsft rsft lctl rctl lalt ralt bspc leftmeta rightmeta leftshift rightshift leftctrl rightctrl leftalt rightalt \
    backspace pgup pgdn pageup pagedown scln semicolon lbrc rbrc leftbrace rightbrace apos apostrophe bksl bsls backslash grv grave comm slsh
    """.split(separator: " ").map(String.init)

    private static let allowed: [String: (count: Int, why: String)] = [
        "AeroSpaceShortcuts.swift": (9, "AeroSpace's names"),
        "AtlasLegend.swift": (9, "the words printed on one style of keycap"),
        "AutoShiftCollectionView.swift": (8, "the keys of Auto Shift"),
        "CustomRuleValidator.swift": (11, "the keys it suggests first"),
        "HomeRowModsConfig.swift": (8, "the modifiers of the home row"),
        "KanataBehaviorRenderer.swift": (4, "which modifiers make Hyper and Meh"),
        "KanataConfiguration+BlockBuilders.swift": (4, "which modifiers make Hyper and Meh"),
        "KanataConfiguration+GridFormatter.swift": (10, "where keys sit in the written file"),
        "KarabinerKeyTranslator.swift": (20, "Karabiner's names"),
        "KeyAnswerSentence.swift": (9, "the words of a sentence, which say left or right"),
        "KeyDisplayFormatter.swift": (10, "the words beside a symbol"),
        "KeyNames.swift": (37, "the table"),
        "KeySuggestionCatalog.swift": (19, "a separate tool that does not link KeyPath's rules"),
        "KeyboardCapture.swift": (22, "which modifier a key is, and the media keys' own numbers"),
        "KeyboardVisualizationViewModel+TCP.swift": (4, "which modifiers make Hyper and Meh"),
        "KeycapLayoutRole.swift": (22, "the pictures on the function row"),
        "LayerKeyMapper+Simulation.swift": (4, "which modifiers make Hyper and Meh"),
        "LayerMappingBuilder.swift": (4, "Shift and Control, for a rule's variants"),
        "OmniWMShortcuts.swift": (9, "OmniWM's names"),
        "OverlayKeycapView+IconModsLegend.swift": (8, "reads a keycap's label, not a name"),
        "OverlayMapperSection+BehaviorRows.swift": (4, "the modifiers a Hold is offered"),
        "PackRegistry.swift": (11, "the keys each pack uses"),
        "QMKKeycodeMapping+LocaleAliases.swift": (7, "QMK's names"),
        "QMKKeymapParser.swift": (20, "QMK's names"),
        "RuleCollectionConfiguration.swift": (25, "the keys each rule is offered for"),
        "RulesSummaryView+MappingTable.swift": (12, "shortens a whole expression"),
        "SimpleModsCatalog.swift": (6, "the changes it offers"),
        "SimulatorViewModel.swift": (10, "the words on the simulator's keys"),
        "SpacemanShortcuts.swift": (9, "Spaceman's names"),
        "VallackZoneMap.swift": (24, "where keys sit on the board"),
        "WindowManagerMenu.swift": (15, "the keys of the menu, in order")
    ]

    func testNobodyKeepsAnotherListOfKeyNames() throws {
        var found: [String: Int] = [:]
        for file in try LintScanner.swiftFiles(under: LintScanner.path("Sources")) {
            let code = try String(contentsOf: file, encoding: .utf8)
                .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            let named = Self.names.filter { code.range(of: "\"\($0)\"", options: .caseInsensitive) != nil }.count
            let codes = code.matches(of: /\b\d{1,3}: "[^"]{1,14}"/).count
            let cases = code.matches(of: /case \d{1,3}(, \d{1,3})*: (return )?"/).count
            if named >= 4 || codes >= 6 || cases >= 4 { found[file.lastPathComponent] = named + codes + cases }
        }
        XCTAssertEqual(Set(found.keys).subtracting(Self.allowed.keys), [], "Look these keys up in KeyNames, or say here why not.")
        // So that a file allowed one list does not gain another.
        let grown = found.filter { $0.value > Self.allowed[$0.key]?.count ?? .max }
        XCTAssertEqual(grown, [:], "Look the new ones up in KeyNames, or raise the count here and say why.")
        XCTAssertEqual(Set(Self.allowed.keys).subtracting(found.keys), [], "These no longer name many keys. Take them off the list.")
    }
}
