import KeyPathCore
@testable import KeyPathRulesCore
import XCTest

final class KanataConfigurationParsingTests: XCTestCase {
    func testGeneratedSemicolonMappingPreservesTrailingKeysAndNextRow() throws {
        let mappings = [
            KeyMapping(input: "l", action: .keystroke(key: ";")),
            KeyMapping(input: ";", action: .keystroke(key: "a")),
            KeyMapping(input: "ret", action: .keystroke(key: "b")),
            KeyMapping(input: "z", action: .keystroke(key: "c"))
        ]
        let generated = KanataConfiguration.generateFromMappings(mappings)
        let parsed = try KanataConfiguration.parse(generated, path: #function, lastModified: .distantPast)
        for mapping in mappings {
            XCTAssertEqual(parsed.keyMappings.first { $0.input == mapping.input }?.action, mapping.action, mapping.input)
        }
    }

    func testRowsCanStartWithSemicolonAndEndWithComments() throws {
        let content = """
        (defsrc
          ;; ignored
          ; a ;; q w
          b c
        )
        (deflayer base
          x y
          ; z ;; u v
        )
        """
        let parsed = try KanataConfiguration.parse(content, path: #function, lastModified: .distantPast)
        XCTAssertEqual(parsed.keyMappings.map(\.input), [";", "a", "b", "c"])
        XCTAssertEqual(parsed.keyMappings.map(\.action.kanataOutput), ["x", "y", ";", "z"])
    }

    func testSemicolonInChordsAndSequences() throws {
        let content = """
        (defchords nav 200
          (a b) ; ;; ignore (
          (b c) esc
        )
        (defseq punctuation (; b)) ;; (defseq ignored (x))
        """
        let parsed = try KanataConfiguration.parse(content, path: #function, lastModified: .distantPast)
        XCTAssertEqual(parsed.chordGroups.first?.chords.map(\.action), [";", "esc"])
        XCTAssertEqual(parsed.sequences, [.init(name: "punctuation", keys: [";", "b"])])
    }

    func testNestedSequenceGroupsAndFollowingKeysSurviveCommentsAndQuotedLookalikes() {
        let content = ##"""
        ;; (defseq line (j))
        (defvar text "(defseq quoted (a))" body r#"((
        ;; (defseq raw (x))
        "#)
        #| ) (defseq block (h)) |#
        (defseq first (O-(a b) z) second (S-(x C-(a b)) ;))
        (defseq third (c ;; ) (defseq comment (h))
                       d))
        """##
        XCTAssertEqual(KanataDefseqParser.parseSequences(from: content), [
            .init(name: "first", keys: ["O-(a b)", "z"]),
            .init(name: "second", keys: ["S-(x C-(a b))", ";"]),
            .init(name: "third", keys: ["c", "d"])
        ])
    }

    func testIncompleteOrIndirectDefinitionsAreNeverPartiallyRegenerated() {
        for text in [
            "(defseq valid (a) incomplete)",
            "(defseq first (a))(defseq second (O-(x y) z)",
            "(defseq first (a)) #| unterminated",
            "(defseq first $keys)",
            "(platform (macos) (defseq platform-specific (h)))",
            "(include custom.kbd)"
        ] {
            XCTAssertThrowsError(try HandwrittenSequences.read(text), text)
        }
    }

    func testCommentMarkersCannotOpenOrHideOtherComments() throws {
        let content = """
        #| old binding ;; note |#
        (defseq first (a b)) ;; #| ignored
        (defseq second (; c))
        #| disabled
        (defseq ignored (d e))
        ;; |# (defseq third (f g))
        """
        let parsed = try KanataConfiguration.parse(content, path: #function, lastModified: .distantPast)
        XCTAssertEqual(parsed.sequences.map(\.name), ["first", "second", "third"])
    }

    func testRawStringCanContainQuotesAndCommentMarkersAcrossLines() {
        let code = ##"""
        (cmd r#"echo " ;; literal
        #| still literal"#)
        """##
        XCTAssertEqual(KanataConfigTokenizer.stripComments(code + ";; ignored"), code)
    }

    func testDoubleSemicolonInsideTokenOrStringIsLiteral() {
        let code = #"(macro "a ;; b" @name;;suffix)"#
        XCTAssertEqual(KanataConfigTokenizer.stripComments(code + ";; ignored"), code)
    }
}
