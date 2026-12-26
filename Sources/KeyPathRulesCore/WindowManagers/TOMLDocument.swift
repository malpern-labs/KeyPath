import Foundation

/// The part of TOML that window manager settings files use: tables, arrays of
/// tables, dotted and quoted keys, strings, booleans, numbers and arrays.
/// Read only. A line it can't read is reported in `unreadableLines`, never guessed.
package struct TOMLDocument: Equatable, Sendable {
    package indirect enum Value: Equatable, Sendable {
        case string(String)
        case bool(Bool)
        /// Numbers and dates, as written. No reader needs their value.
        case other(String)
        case array([Value])
        case table([String: Value])

        package var string: String? {
            if case let .string(value) = self { value } else { nil }
        }

        package var bool: Bool? {
            if case let .bool(value) = self { value } else { nil }
        }

        package var array: [Value]? {
            if case let .array(value) = self { value } else { nil }
        }

        package var table: [String: Value]? {
            if case let .table(value) = self { value } else { nil }
        }
    }

    package private(set) var root: [String: Value] = [:]
    package private(set) var unreadableLines: [Int] = []

    package init(_ text: String) {
        var parser = Parser(text)
        var table: [String] = []
        while parser.skipToStatement() {
            let line = parser.line
            do {
                if parser.take("[") {
                    let isArray = parser.take("[")
                    let path = try parser.keyPath()
                    try parser.expect("]")
                    if isArray { try parser.expect("]") }
                    try parser.endOfLine()
                    table = path
                    if isArray { try Self.append(at: path[...], in: &root) }
                    else { try Self.insert(nil, at: path[...], in: &root) }
                } else {
                    let path = try parser.keyPath()
                    try parser.expect("=")
                    let value = try parser.value()
                    try parser.endOfLine()
                    try Self.insert(value, at: (table + path)[...], in: &root)
                }
            } catch {
                unreadableLines.append(line)
                parser.skipLine()
            }
        }
    }

    package subscript(path: String...) -> Value? {
        path.reduce(Value.table(root)) { $0?.table?[$1] }
    }

    private struct Unreadable: Error {}

    /// A nil value declares a table. An array of tables is entered at its last one.
    private static func insert(_ value: Value?, at path: ArraySlice<String>, in table: inout [String: Value]) throws {
        guard let key = path.first else { return }
        let rest = path.dropFirst()
        if rest.isEmpty, let value {
            guard table[key] == nil else { throw Unreadable() }
            table[key] = value
            return
        }
        switch table[key] {
        case nil:
            var child: [String: Value] = [:]
            try insert(value, at: rest, in: &child)
            table[key] = .table(child)
        case var .table(child):
            try insert(value, at: rest, in: &child)
            table[key] = .table(child)
        case var .array(items):
            guard case var .table(child)? = items.last else { throw Unreadable() }
            try insert(value, at: rest, in: &child)
            items[items.count - 1] = .table(child)
            table[key] = .array(items)
        default:
            throw Unreadable()
        }
    }

    private static func append(at path: ArraySlice<String>, in table: inout [String: Value]) throws {
        guard let key = path.first else { return }
        guard path.count == 1 else {
            var child: [String: Value]
            switch table[key] {
            case nil: child = [:]
            case let .table(existing): child = existing
            case let .array(items):
                guard case let .table(last)? = items.last else { throw Unreadable() }
                child = last
                try append(at: path.dropFirst(), in: &child)
                table[key] = .array(items.dropLast() + [.table(child)])
                return
            default: throw Unreadable()
            }
            try append(at: path.dropFirst(), in: &child)
            table[key] = .table(child)
            return
        }
        guard let items = table[key]?.array ?? (table[key] == nil ? [] : nil) else { throw Unreadable() }
        table[key] = .array(items + [.table([:])])
    }

    private struct Parser {
        private let text: [Character]
        private var index = 0
        private(set) var line = 1

        init(_ text: String) {
            self.text = Array(text)
        }

        private var next: Character? {
            index < text.count ? text[index] : nil
        }

        private mutating func advance() {
            if text[index].isNewline { line += 1 }
            index += 1
        }

        private mutating func skipSpaces() {
            while let next, next == " " || next == "\t" {
                advance()
            }
        }

        mutating func skipLine() {
            while let next, !next.isNewline {
                advance()
            }
        }

        /// Blank lines and comments, inside an array as well as between statements.
        @discardableResult
        mutating func skipToStatement() -> Bool {
            while let next {
                if next.isWhitespace { advance() }
                else if next == "#" { skipLine() }
                else { return true }
            }
            return false
        }

        mutating func take(_ character: Character) -> Bool {
            skipSpaces()
            guard next == character else { return false }
            advance()
            return true
        }

        mutating func expect(_ character: Character) throws {
            guard take(character) else { throw Unreadable() }
        }

        mutating func endOfLine() throws {
            skipSpaces()
            if next == "#" { skipLine() }
            guard next == nil || next?.isNewline == true else { throw Unreadable() }
        }

        mutating func keyPath() throws -> [String] {
            var path: [String] = []
            repeat {
                skipSpaces()
                if next == "\"" || next == "'" {
                    try path.append(quoted())
                } else {
                    try path.append(bare { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "-" || $0 == "_" })
                }
            } while take(".")
            return path
        }

        private mutating func bare(_ allowed: (Character) -> Bool) throws -> String {
            var word = ""
            while let next, allowed(next) {
                word.append(next)
                advance()
            }
            guard !word.isEmpty else { throw Unreadable() }
            return word
        }

        private mutating func quoted() throws -> String {
            guard let quote = next else { throw Unreadable() }
            // Multi-line strings ("""…""") aren't read.
            guard !(index + 2 < text.count && text[index + 1] == quote && text[index + 2] == quote) else { throw Unreadable() }
            advance()
            var value = ""
            while let character = next, !character.isNewline {
                advance()
                if character == quote { return value }
                guard character == "\\", quote == "\"" else {
                    value.append(character)
                    continue
                }
                guard let escape = next else { throw Unreadable() }
                advance()
                switch escape {
                case "\"", "\\": value.append(escape)
                case "t": value.append("\t")
                case "n": value.append("\n")
                case "r": value.append("\r")
                default: throw Unreadable()
                }
            }
            throw Unreadable()
        }

        mutating func value() throws -> Value {
            skipSpaces()
            switch next {
            case "\"", "'":
                return try .string(quoted())
            case "[":
                advance()
                var items: [Value] = []
                while skipToStatement() {
                    if take("]") { return .array(items) }
                    try items.append(value())
                    skipToStatement()
                    if take("]") { return .array(items) }
                    try expect(",")
                }
                throw Unreadable()
            case "{":
                advance()
                var table: [String: Value] = [:]
                if take("}") { return .table(table) }
                repeat {
                    let path = try keyPath()
                    try expect("=")
                    try TOMLDocument.insert(value(), at: path[...], in: &table)
                } while take(",")
                try expect("}")
                return .table(table)
            default:
                let word = try bare { $0.isASCII && ($0.isLetter || $0.isNumber) || "+-_.:".contains($0) }
                if word == "true" || word == "false" { return .bool(word == "true") }
                guard word.contains(where: \.isNumber) || word.hasSuffix("inf") || word.hasSuffix("nan") else { throw Unreadable() }
                return .other(word)
            }
        }
    }
}
