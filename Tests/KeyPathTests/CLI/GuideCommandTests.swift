import ArgumentParser
import Foundation
@testable import KeyPathCLI
import KeyPathRulesCore
import Testing

/// People paste these commands from the public guides, so each one must parse
/// and name real keys.
struct GuideCommandTests {
    @Test func everyGuideCommandParsesAndNamesRealKeys() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var checked = 0
        for folder in ["guides", "getting-started", "migration"] {
            let directory = root.appendingPathComponent(folder)
            for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where file.pathExtension == "md"
            {
                for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n") {
                    #expect(!line.hasPrefix("keypath "), "\(file.lastPathComponent): the installed command is keypath-cli: \(line)")
                    guard line.hasPrefix("keypath-cli "), !line.contains("<"), !line.contains("--help") else { continue }
                    try check(line, in: file.lastPathComponent)
                    checked += 1
                }
            }
        }
        #expect(checked > 50)
    }

    @Test func keyNameTableListsRealKeys() throws {
        let guide = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("guides/remapping.md")
        let table = try #require(String(contentsOf: guide, encoding: .utf8)
            .components(separatedBy: "### Common key names").last?.components(separatedBy: "\n## ").first)
        let names = table.components(separatedBy: "\n").compactMap { line -> String? in
            let cells = line.components(separatedBy: "`")
            return cells.count == 3 ? cells[1] : nil
        }
        #expect(names.count == 8)
        for name in names {
            #expect(SimulatorFacade().validateKey(name) != nil, "unknown key '\(name)'")
        }
    }

    private func check(_ line: String, in file: String) throws {
        let command: any ParsableCommand
        do {
            command = try KeyPathCLI.parseAsRoot(Array(words(line).dropFirst()))
        } catch {
            Issue.record("\(file): \(line)\n\(KeyPathCLI.message(for: error))")
            return
        }
        let keys: [String?] = switch command {
        case let command as RemapShortcut: [command.rule.input, command.rule.output, command.rule.tap, command.rule.hold]
        case let command as UnmapShortcut: [command.rule.input]
        case let command as RuleAdd: [command.input, command.output, command.tap, command.hold]
        case let command as RuleEnsure: [command.input, command.output]
        case let command as RuleShow: [command.input]
        case let command as RuleEnable: [command.input]
        case let command as RuleDisable: [command.input]
        case let command as RuleRemove: [command.input]
        default: []
        }
        for key in keys.compactMap(\.self) {
            #expect(SimulatorFacade().validateKey(key) != nil, "\(file): unknown key '\(key)' in: \(line)")
        }
    }

    /// Splits as a shell would for these examples: quotes group words, and `#` or `>` ends the command.
    private func words(_ line: String) -> [String] {
        var words: [String] = []
        var word = ""
        var quote: Character?
        for character in line {
            if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#" || character == ">" {
                break
            } else if character == " " {
                if !word.isEmpty { words.append(word) }
                word = ""
            } else {
                word.append(character)
            }
        }
        if !word.isEmpty { words.append(word) }
        return words
    }
}
