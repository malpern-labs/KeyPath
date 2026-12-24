import Foundation

package enum KanataConfigTokenizer {
    /// Scan a single Kanata token. Quotes, raw strings and comments can all
    /// contain parentheses. A single semicolon is a key, even before a comment.
    private static func takeToken(_ remaining: inout Substring) -> Substring? {
        let source = remaining
        guard let character = source.first else { return nil }
        if source.hasPrefix(";;") {
            remaining = source.drop(while: { !$0.isNewline })
        } else if source.hasPrefix("#|") {
            guard let end = source.dropFirst(2).range(of: "|#") else { return nil }
            remaining = source[end.upperBound...]
        } else if source.hasPrefix("r#\"") {
            guard let end = source.dropFirst(3).range(of: "\"#") else { return nil }
            remaining = source[end.upperBound...]
        } else if character == "\"" {
            let rest = source.dropFirst().drop(while: { $0 != "\"" && !$0.isNewline })
            guard rest.first == "\"" else { return nil }
            remaining = rest.dropFirst()
        } else if character == "(" || character == ")" {
            remaining = source.dropFirst()
        } else if character.isWhitespace {
            remaining = source.drop(while: \.isWhitespace)
        } else {
            remaining = source.drop(while: { !$0.isWhitespace && $0 != "(" && $0 != ")" && $0 != "\"" })
        }
        return source[..<remaining.startIndex]
    }

    package static func stripComments(_ content: String) -> String {
        guard content.contains(";;") || content.contains("#|") else { return content }
        var remaining = content[...]
        var result = ""
        while let token = takeToken(&remaining) {
            if token.hasPrefix(";;") { continue }
            if token.hasPrefix("#|") {
                result.append(" ")
            } else {
                result.append(contentsOf: token)
            }
        }
        if !remaining.hasPrefix("#|") { result.append(contentsOf: remaining) }
        return result
    }

    /// Return the exact source ranges of the immediate children of a list
    /// (or file). Never hand a partial list to a configuration writer.
    package static func expressions(in source: Substring, keepingComments: Bool = false) -> [Substring]? {
        var remaining = source
        var result: [Substring] = []
        var start = source.startIndex
        var depth = 0
        while let token = takeToken(&remaining) {
            if token == "(" {
                if depth == 0 { start = token.startIndex }
                depth += 1
            } else if token == ")" {
                guard depth > 0 else { return nil }
                depth -= 1
                if depth == 0 { result.append(source[start ..< token.endIndex]) }
            } else if depth == 0, token.first?.isWhitespace == false {
                if !keepingComments, token.hasPrefix(";;") || token.hasPrefix("#|") { continue }
                result.append(token)
            }
        }
        guard depth == 0, remaining.isEmpty else { return nil }
        return result
    }

    /// A form's first token, ignoring whitespace and comments after the open.
    package static func head(of form: Substring) -> Substring? {
        guard form.first == "(" else { return nil }
        var remaining = form.dropFirst()
        while let token = takeToken(&remaining) {
            if token.first?.isWhitespace == true || token.hasPrefix(";;") || token.hasPrefix("#|") { continue }
            return token
        }
        return nil
    }

    /// Tokenize a Kanata config line while keeping parenthesized expressions intact.
    package static func tokenize(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var depth = 0

        for char in line {
            if char == "(" {
                depth += 1
                current.append(char)
            } else if char == ")" {
                depth = max(0, depth - 1)
                current.append(char)
                if depth == 0, !current.isEmpty {
                    tokens.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                }
            } else if char.isWhitespace, depth == 0 {
                if !current.isEmpty {
                    tokens.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                }
            } else {
                current.append(char)
            }
        }

        if !current.isEmpty {
            tokens.append(current.trimmingCharacters(in: .whitespaces))
        }

        return tokens
    }
}
