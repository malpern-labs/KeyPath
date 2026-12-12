import Foundation

package enum KanataConfigTokenizer {
    /// Match Kanata's sexpr lexer. A lone semicolon is a key. Both comment
    /// markers start tokens, and neither has meaning inside a string or comment.
    package static func stripComments(_ content: String) -> String {
        guard content.contains(";;") || content.contains("#|") else { return content }
        var remaining = content[...]
        var result = ""
        var atTokenStart = true
        while let character = remaining.first {
            if atTokenStart, remaining.hasPrefix(";;") {
                remaining = remaining.drop(while: { !$0.isNewline })
            } else if atTokenStart, remaining.hasPrefix("#|") {
                guard let end = remaining.dropFirst(2).range(of: "|#") else { break }
                result.append(" ")
                remaining = remaining[end.upperBound...]
            } else if atTokenStart, remaining.hasPrefix("r#\"") {
                guard let end = remaining.dropFirst(3).range(of: "\"#") else {
                    result.append(contentsOf: remaining)
                    break
                }
                result.append(contentsOf: remaining[..<end.upperBound])
                remaining = remaining[end.upperBound...]
            } else if character == "\"" {
                let body = remaining.dropFirst().prefix { $0 != "\"" && !$0.isNewline }
                result.append(contentsOf: remaining[..<body.endIndex])
                remaining = remaining[body.endIndex...]
                if remaining.first == "\"" {
                    result.append(remaining.removeFirst())
                }
                atTokenStart = true
            } else {
                result.append(remaining.removeFirst())
                atTokenStart = character.isWhitespace || character == "(" || character == ")"
            }
        }
        return result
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
