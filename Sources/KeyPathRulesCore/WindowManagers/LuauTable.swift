import Foundation

/// A Luau settings file that returns one table written out in full, either directly or
/// through a local name. KeyPath never runs Luau: a value that takes code to work out is
/// `.unread`, and a file whose table could change after it is written is refused.
package struct LuauTable: Equatable, Sendable {
    package struct Value: Equatable, Sendable {
        package indirect enum Kind: Equatable, Sendable {
            case string(String)
            case bool(Bool)
            case table(LuauTable)
            /// A number, which no reader needs, or code.
            case unread
        }

        package let line: Int
        package let kind: Kind

        package var string: String? {
            if case let .string(value) = kind { value } else { nil }
        }

        package var bool: Bool? {
            if case let .bool(value) = kind { value } else { nil }
        }

        package var table: LuauTable? {
            if case let .table(value) = kind { value } else { nil }
        }
    }

    package struct Unreadable: Error, Equatable {
        package let line: Int
    }

    package fileprivate(set) var fields: [String: Value] = [:]
    package fileprivate(set) var list: [Value] = []

    package init(settings text: String) throws {
        var parser = try Parser(text)
        self = try parser.file()
    }

    fileprivate init() {}
}

private enum Token: Equatable {
    case name(String), string(String), symbol(Character), number
    /// Text KeyPath doesn't work out: `` `{x}` `` and unusual escapes.
    case unreadString
    case end
}

private struct Parser {
    typealias Value = LuauTable.Value
    private var tokens: [(token: Token, line: Int)]
    private var index = 0

    init(_ text: String) throws {
        var lexer = Lexer(text)
        tokens = try lexer.tokens()
    }

    private var token: Token {
        tokens[index].token
    }

    private var line: Int {
        tokens[index].line
    }

    private var unreadable: LuauTable.Unreadable {
        .init(line: line)
    }

    private mutating func advance() {
        if index < tokens.count - 1 { index += 1 }
    }

    private mutating func take(_ wanted: Token) -> Bool {
        guard token == wanted else { return false }
        advance()
        return true
    }

    private mutating func expect(_ wanted: Token) throws {
        guard take(wanted) else { throw unreadable }
    }

    private mutating func name() throws -> String {
        guard case let .name(name) = token else { throw unreadable }
        advance()
        return name
    }

    /// `local name: Type = value` any number of times, then `return`. Any other
    /// statement could change the table, so the file is refused.
    mutating func file() throws -> LuauTable {
        var locals: [String: Value] = [:]
        while take(.name("local")) {
            let name = try name()
            if take(.symbol(":")) {
                while token != .symbol("="), token != .end {
                    advance()
                }
            }
            try expect(.symbol("="))
            locals[name] = try literal()
            _ = take(.symbol(";"))
        }
        try expect(.name("return"))
        let start = unreadable
        let returned: Value
        if case let .name(name) = token, let value = locals[name] {
            returned = value
            advance()
        } else {
            returned = try literal()
        }
        _ = take(.symbol(";"))
        guard token == .end else { throw unreadable }
        guard let table = returned.table else { throw start }
        return table
    }

    private mutating func literal() throws -> Value {
        let start = line
        let kind: Value.Kind
        switch token {
        case let .string(text): kind = .string(text)
        case .name("true"): kind = .bool(true)
        case .name("false"): kind = .bool(false)
        case .number: kind = .unread
        case .symbol("{"): return try Value(line: start, kind: .table(table()))
        default: throw unreadable
        }
        advance()
        return Value(line: start, kind: kind)
    }

    private mutating func table() throws -> LuauTable {
        try expect(.symbol("{"))
        var table = LuauTable()
        while !take(.symbol("}")) {
            var key: String?
            if take(.symbol("[")) {
                guard case let .string(text) = token else { throw unreadable }
                advance()
                try expect(.symbol("]"))
                try expect(.symbol("="))
                key = text
            } else if case let .name(name) = token, tokens[index + 1].token == .symbol("="), tokens[index + 2].token != .symbol("=") {
                (index, key) = (index + 2, name)
            }
            let value = try element()
            if let key { table.fields[key] = value } else { table.list.append(value) }
            guard take(.symbol(",")) || take(.symbol(";")) || token == .symbol("}") else { throw unreadable }
        }
        return table
    }

    /// A value inside a table. One that isn't a plain literal is skipped to its end.
    private mutating func element() throws -> Value {
        let (start, startLine) = (index, line)
        let ends: [Token] = [.symbol(","), .symbol(";"), .symbol("}")]
        if let value = try? literal(), ends.contains(token) { return value }
        // Not a literal, or one with more after it. A mistake inside a nested table is
        // found again below or leaves the brackets uneven.
        index = start
        var depth = 0
        while depth > 0 || !ends.contains(token) {
            switch token {
            case .symbol("("), .symbol("{"), .symbol("["): depth += 1
            case .symbol(")"), .symbol("}"), .symbol("]"): depth -= 1
            // A function has statements and commas of its own.
            case .end, .name("function"): throw unreadable
            default: break
            }
            guard depth >= 0 else { throw unreadable }
            advance()
        }
        guard index > start else { throw unreadable }
        return Value(line: startLine, kind: .unread)
    }
}

private struct Lexer {
    private let text: [Unicode.Scalar]
    private var index = 0
    private var line = 1

    init(_ source: String) {
        text = Array(source.unicodeScalars)
    }

    private func peek(_ offset: Int = 0) -> Unicode.Scalar? {
        index + offset < text.count ? text[index + offset] : nil
    }

    private mutating func next() -> Unicode.Scalar? {
        guard let scalar = peek() else { return nil }
        index += 1
        if scalar == "\n" { line += 1 }
        return scalar
    }

    mutating func tokens() throws -> [(token: Token, line: Int)] {
        var result: [(token: Token, line: Int)] = []
        while let scalar = peek() {
            let start = line
            if scalar.properties.isWhitespace {
                _ = next()
            } else if scalar == "-", peek(1) == "-" {
                index += 2
                if try longText() == nil {
                    while let scalar = peek(), scalar != "\n" {
                        _ = next()
                    }
                }
            } else if let long = try longText() {
                result.append((.string(long), start))
            } else if scalar == "\"" || scalar == "'" || scalar == "`" {
                try result.append((quoted(), start))
            } else if Self.isWord(scalar) {
                var word = ""
                while let scalar = peek(), Self.isWord(scalar) || (scalar == "." && word.first?.isNumber == true) {
                    word.unicodeScalars.append(scalar)
                    index += 1
                }
                result.append((word.first?.isNumber == true ? .number : .name(word), start))
            } else {
                result.append((.symbol(Character(scalar)), start))
                index += 1
            }
        }
        // Two, so a look past the last token stays inside.
        return result + [(.end, line), (.end, line)]
    }

    private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || (scalar.isASCII && scalar.properties.isAlphabetic) || ("0" ... "9").contains(scalar)
    }

    /// `[[text]]` or `[=[text]=]`, or nil when that isn't what comes next.
    private mutating func longText() throws -> String? {
        var level = 0
        guard peek() == "[" else { return nil }
        while peek(1 + level) == "=" {
            level += 1
        }
        guard peek(1 + level) == "[" else { return nil }
        let start = line
        index += level + 2
        let end = ["]"] + Array(repeating: "=" as Unicode.Scalar, count: level) + ["]"]
        var result = String.UnicodeScalarView()
        while index + end.count <= text.count {
            if Array(text[index ..< index + end.count]) == end {
                index += end.count
                return String(result)
            }
            if let scalar = next() { result.append(scalar) }
        }
        throw LuauTable.Unreadable(line: start)
    }

    private mutating func quoted() throws -> Token {
        let start = line
        let quote = next()
        var (result, isPlain) = (String.UnicodeScalarView(), quote != "`")
        while let scalar = next() {
            if scalar == quote { return isPlain ? .string(String(result)) : .unreadString }
            if scalar == "\n", quote != "`" { break }
            guard scalar == "\\" else {
                result.append(scalar)
                continue
            }
            switch next() {
            case let escaped? where ["\"", "'", "\\", "`"].contains(escaped): result.append(escaped)
            case "n": result.append("\n")
            case "t": result.append("\t")
            default: isPlain = false
            }
        }
        throw LuauTable.Unreadable(line: start)
    }
}
