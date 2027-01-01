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

    private static let allowed: [String: String] = [
        "AeroSpaceShortcuts.swift": "AeroSpace's names",
        "AutoShiftCollectionView.swift": "the keys of Auto Shift",
        "CustomRuleValidator.swift": "the keys it suggests first",
        "HomeRowModsConfig.swift": "the modifiers of the home row",
        "KanataBehaviorRenderer.swift": "which modifiers make Hyper and Meh",
        "KanataConfiguration+BlockBuilders.swift": "which modifiers make Hyper and Meh",
        "KanataConfiguration+GridFormatter.swift": "where keys sit in the written file",
        "KarabinerKeyTranslator.swift": "Karabiner's names",
        "KeyAnswerSentence.swift": "the words of a sentence, which say left or right",
        "KeyDisplayFormatter.swift": "the words beside a symbol",
        "KeyNames.swift": "the table",
        "KeySuggestionCatalog.swift": "a separate tool that does not link KeyPath's rules",
        "KeyboardCapture.swift": "which modifier a key is, and the media keys' own numbers",
        "KeyboardVisualizationViewModel+TCP.swift": "which modifiers make Hyper and Meh",
        "KeycapLayoutRole.swift": "the pictures on the function row",
        "LayerKeyMapper+Simulation.swift": "which modifiers make Hyper and Meh",
        "LayerMappingBuilder.swift": "Shift and Control, for a rule's variants",
        "OmniWMShortcuts.swift": "OmniWM's names",
        "OverlayKeycapView+IconModsLegend.swift": "reads a keycap's label, not a name",
        "OverlayMapperSection+BehaviorRows.swift": "the modifiers a Hold is offered",
        "PackRegistry.swift": "the keys each pack uses",
        "QMKKeycodeMapping+LocaleAliases.swift": "QMK's names",
        "QMKKeymapParser.swift": "QMK's names",
        "RuleCollectionConfiguration.swift": "the keys each rule is offered for",
        "RulesSummaryView+MappingTable.swift": "shortens a whole expression",
        "SimpleModsCatalog.swift": "the changes it offers",
        "SimulatorViewModel.swift": "the words on the simulator's keys",
        "SpacemanShortcuts.swift": "Spaceman's names",
        "VallackZoneMap.swift": "where keys sit on the board",
        "WindowManagerMenu.swift": "the keys of the menu, in order"
    ]

    func testNobodyKeepsAnotherListOfKeyNames() throws {
        var found: [String: Int] = [:]
        for file in try LintScanner.swiftFiles(under: LintScanner.path("Sources")) {
            let code = try String(contentsOf: file, encoding: .utf8)
                .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            let named = Self.names.filter { code.range(of: "\"\($0)\"", options: .caseInsensitive) != nil }.count
            let codes = code.matches(of: /\b\d{1,3}: "[^"]{1,14}"/).count
            if named >= 4 || codes >= 6 { found[file.lastPathComponent] = max(named, codes) }
        }
        XCTAssertEqual(Set(found.keys).subtracting(Self.allowed.keys), [], "Look these keys up in KeyNames, or say here why not.")
        XCTAssertEqual(Set(Self.allowed.keys).subtracting(found.keys), [], "These no longer name many keys. Take them off the list.")
    }
}
