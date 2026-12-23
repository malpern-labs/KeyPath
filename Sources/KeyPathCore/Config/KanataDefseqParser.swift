import Foundation

/// A projection for inspection and conflict checks. Writers keep the original
/// source ranges, since arbitrary Kanata expressions need not fit this model.
public enum KanataDefseqParser {
    public struct ParsedSequence: Hashable, Sendable {
        public let name: String
        public let keys: [String]

        public init(name: String, keys: [String]) {
            self.name = name
            self.keys = keys
        }
    }

    public static func parseSequences(from content: String) -> [ParsedSequence] {
        guard content.contains("defseq"),
              let forms = KanataConfigTokenizer.expressions(in: content[...])
        else { return [] }
        var seen = Set<ParsedSequence>()
        return forms.filter { KanataConfigTokenizer.head(of: $0) == "defseq" }
            .flatMap { rows(in: $0) ?? [] }
            .filter { seen.insert($0).inserted }
    }

    /// Only inline pairs can be projected. In particular, a variable in place
    /// of a key list needs Kanata's evaluation environment.
    package static func rows(in form: Substring) -> [ParsedSequence]? {
        guard let fields = KanataConfigTokenizer.expressions(in: form.dropFirst().dropLast()),
              fields.first == "defseq", fields.count > 1, fields.count % 2 == 1
        else { return nil }
        var rows: [ParsedSequence] = []
        for index in stride(from: 1, to: fields.count, by: 2) {
            let name = fields[index]
            let list = fields[index + 1]
            guard name.first != "(", list.first == "(",
                  let tokens = KanataConfigTokenizer.expressions(in: list.dropFirst().dropLast()),
                  !tokens.isEmpty
            else { return nil }
            var keys: [String] = []
            for (i, token) in tokens.enumerated() {
                // Keep the overlap or modifier prefix with its entire group.
                if token.first == "(", i > 0, tokens[i - 1].last == "-" {
                    keys[keys.count - 1] += token
                } else {
                    keys.append(String(token))
                }
            }
            rows.append(ParsedSequence(name: String(name), keys: keys))
        }
        return rows
    }
}
