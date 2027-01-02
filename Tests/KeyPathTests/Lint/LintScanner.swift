import Foundation
import XCTest

/// Reads the source for the checks in this folder. A check is only as good as what it reads, and one that
/// finds nothing looks the same as one that passes. So:
///
/// - to say that something is nowhere, use `assertNone`, which first finds the examples you plant;
/// - to count what is there, use `matchingLines`, which fails when there is nothing;
/// - a folder has a fewest number of files here, so a scan fails when the code has moved away.
enum LintScanner {
    /// The fewest Swift files a scan of each folder may find: most of what is there, with room to delete some.
    private static let fewestFiles = [
        "Sources": 700,
        "Sources/KeyPathApp": 1,
        "Sources/KeyPathAppKit": 450,
        "Sources/KeyPathAppKit/CLI": 1,
        "Sources/KeyPathAppKit/Services/Packs": 3,
        "Sources/KeyPathAppKit/UI/Gallery": 14,
        "Sources/KeyPathAppKit/UI/Mapper": 20,
        "Sources/KeyPathAppKit/UI/Overlay": 90,
        "Sources/KeyPathCLI": 45,
        "Sources/KeyPathCLISupport": 4,
        "Sources/KeyPathInstallationWizard": 35,
        "Sources/KeyPathInstallationWizard/UI/Pages": 4,
        "Tests": 550,
        "Tests/KeyPathTests": 400
    ]

    enum Error: Swift.Error, CustomStringConvertible {
        case couldNotEnumerate(String)
        case noFewestFiles(String)
        case tooFewFiles(String, found: Int, fewest: Int)
        case foundNothing([String])
        case missingFunction(String, String)
        case missingFunctionBrace(String, String)
        case unterminatedFunction(String, String)

        var description: String {
            switch self {
            case let .couldNotEnumerate(path):
                "Could not enumerate \(path)"
            case let .noFewestFiles(path):
                "Say in LintScanner.fewestFiles how many files \(path) has at least"
            case let .tooFewFiles(path, found, fewest):
                "\(path) has \(found) Swift files, not at least \(fewest). Has the code moved? Then scan where it is now"
            case let .foundNothing(patterns):
                "Nothing matches \(patterns). If that is what you want to check, use assertNone"
            case let .missingFunction(name, path):
                "Could not find func \(name) in \(path)"
            case let .missingFunctionBrace(name, path):
                "Could not find opening brace for func \(name) in \(path)"
            case let .unterminatedFunction(name, path):
                "Could not find closing brace for func \(name) in \(path)"
            }
        }
    }

    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Lint
            .deletingLastPathComponent() // KeyPathTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    static func path(_ relativePath: String) -> URL {
        repositoryRoot.appendingPathComponent(relativePath)
    }

    static func relativePath(_ fileURL: URL) -> String {
        fileURL.path.replacingOccurrences(of: repositoryRoot.path + "/", with: "")
    }

    static func swiftFiles(under root: URL) throws -> [URL] {
        let folder = relativePath(root)
        guard let fewest = fewestFiles[folder] else { throw Error.noFewestFiles(folder) }
        return try swiftFiles(under: root, fewest: fewest)
    }

    static func swiftFiles(under root: URL, fewest: Int) throws -> [URL] {
        let folder = relativePath(root)
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            throw Error.couldNotEnumerate(folder)
        }
        let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        guard files.count >= fewest else { throw Error.tooFewFiles(folder, found: files.count, fewest: fewest) }
        return files
    }

    /// Fails on every line that matches. `paths` are folders of Swift files, or single files, from the repository root.
    /// - Parameters:
    ///   - except: File names, or paths from the repository root, that may have them.
    ///   - planted: Lines the patterns must find. Each pattern needs one, and each line must be found.
    static func assertNone(
        _ patterns: [String], in paths: [String], except: Set<String> = [], planted: [String],
        _ advice: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        prove(patterns, planted: planted, file: file, line: line)
        let files = try paths.flatMap { path in
            let url = Self.path(path)
            return url.pathExtension.isEmpty ? try swiftFiles(under: url) : [url]
        }.filter { !except.contains($0.lastPathComponent) && !except.contains(relativePath($0)) }
        XCTAssertFalse(files.isEmpty, "No files to read", file: file, line: line)
        let found = try files.flatMap { try lines(in: $0, patterns: patterns) }
        XCTAssertEqual(found.sorted(), [], advice, file: file, line: line)
    }

    /// The same, for part of a file, such as a `functionBody`.
    static func assertNone(
        _ patterns: [String], inText text: some StringProtocol, planted: [String],
        _ advice: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        prove(patterns, planted: planted, file: file, line: line)
        XCTAssertFalse(text.isEmpty, "No text to read", file: file, line: line)
        XCTAssertEqual(lines(in: String(text), name: "line", patterns: patterns), [], advice, file: file, line: line)
    }

    /// Every line under a folder that matches, as `path:number: line`. It throws when there are none.
    static func matchingLines(under root: URL, patterns: [String], allowFileNames: Set<String> = []) throws -> [String] {
        let found = try swiftFiles(under: root)
            .filter { !allowFileNames.contains($0.lastPathComponent) }
            .flatMap { try lines(in: $0, patterns: patterns) }
        guard !found.isEmpty else { throw Error.foundNothing(patterns) }
        return found
    }

    static func matchingLines(in fileURL: URL, patterns: [String]) throws -> [String] {
        let found = try lines(in: fileURL, patterns: patterns)
        guard !found.isEmpty else { throw Error.foundNothing(patterns) }
        return found
    }

    private static func prove(_ patterns: [String], planted: [String], file: StaticString, line: UInt) {
        for example in planted where lines(in: example, name: "", patterns: patterns).isEmpty {
            XCTFail("The check does not find: \(example)", file: file, line: line)
        }
        for pattern in patterns where planted.allSatisfy({ lines(in: $0, name: "", patterns: [pattern]).isEmpty }) {
            XCTFail("Plant a line that shows this pattern works: \(pattern)", file: file, line: line)
        }
    }

    private static func lines(in fileURL: URL, patterns: [String]) throws -> [String] {
        try lines(in: String(contentsOf: fileURL, encoding: .utf8), name: relativePath(fileURL), patterns: patterns)
    }

    private static func lines(in text: String, name: String, patterns: [String]) -> [String] {
        let regexes = patterns.compactMap { pattern in
            do { return try NSRegularExpression(pattern: pattern) } catch {
                XCTFail("Not a pattern: \(pattern)")
                return nil
            }
        }
        return text.components(separatedBy: .newlines).enumerated().compactMap { number, line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !isIgnoredLine(trimmed) else { return nil }
            let range = NSRange(line.startIndex..., in: line)
            guard regexes.contains(where: { $0.firstMatch(in: line, range: range) != nil }) else { return nil }
            return "\(name):\(number + 1): \(trimmed)"
        }
    }

    static func functionBody(named functionName: String, in fileURL: URL) throws -> String {
        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        guard let nameRange = contents.range(of: "func \(functionName)") else {
            throw Error.missingFunction(functionName, relativePath(fileURL))
        }
        guard let openBrace = contents[nameRange.lowerBound...].firstIndex(of: "{") else {
            throw Error.missingFunctionBrace(functionName, relativePath(fileURL))
        }

        var depth = 0
        var cursor = openBrace
        while cursor < contents.endIndex {
            let char = contents[cursor]
            if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 {
                    let bodyStart = contents.index(after: openBrace)
                    return String(contents[bodyStart ..< cursor])
                }
            }
            cursor = contents.index(after: cursor)
        }

        throw Error.unterminatedFunction(functionName, relativePath(fileURL))
    }

    private static func isIgnoredLine(_ trimmed: String) -> Bool {
        trimmed.isEmpty ||
            trimmed.hasPrefix("//") ||
            trimmed.hasPrefix("///") ||
            trimmed.hasPrefix("*")
    }
}
