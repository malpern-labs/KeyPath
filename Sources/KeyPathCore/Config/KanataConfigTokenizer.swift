import Foundation

package enum KanataConfigTokenizer {
    package static func stripInlineComment(_ line: String) -> String {
        // Kanata's sexpr lexer recognizes ;; only at the start of a token.
        // A single ; is a key, including at the start of a keyboard row.
        guard line.contains(";;") else { return line }
        var atTokenStart = true
        var quoted = false
        for index in line.indices {
            let character = line[index]
            if character == "\"" {
                quoted.toggle()
                atTokenStart = true
            } else if !quoted {
                if atTokenStart, line[index...].hasPrefix(";;") {
                    return String(line[..<index])
                }
                atTokenStart = character.isWhitespace || character == "(" || character == ")"
            }
        }
        return line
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
