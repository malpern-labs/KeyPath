import Foundation
import XCTest

/// Fails the test. A skip looks the same as a pass in a parallel run, which prints no skips.
private struct EngineMissing: Error, CustomStringConvertible {
    let description: String
}

enum SimulatorFixture {
    static func requirePath() throws -> String {
        let files = FileManager.default
        let environment = ProcessInfo.processInfo.environment
        for key in ["KEYPATH_SIMULATOR_PATH", "KEYPATH_BUNDLED_SIMULATOR_OVERRIDE"] {
            if let path = environment[key], !path.isEmpty {
                // Never pass against a different binary when CI specified one.
                guard files.isExecutableFile(atPath: path) else {
                    throw NSError(domain: "SimulatorFixture", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "\(key) is not executable at \(path)"
                    ])
                }
                return path
            }
        }

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path
        let binary = "KeyPath.app/Contents/Library/KeyPath/kanata-simulator"
        let candidates = [
            "\(root)/build/kanata-simulator", "\(root)/dist/\(binary)",
            "\(files.currentDirectoryPath)/build/kanata-simulator",
            "\(files.currentDirectoryPath)/dist/\(binary)", "/Applications/\(binary)"
        ]
        guard let path = candidates.first(where: { files.isExecutableFile(atPath: $0) }) else {
            throw EngineMissing(description: "Build with Scripts/build-kanata-simulator.sh or set KEYPATH_SIMULATOR_PATH")
        }
        return path
    }
}

/// The engine that checks a config, for every test that runs `kanata --check`.
enum KanataFixture {
    static func requirePath() throws -> String {
        let files = FileManager.default
        if let path = ProcessInfo.processInfo.environment["KEYPATH_KANATA_PATH"], !path.isEmpty {
            // Never pass against a different binary when CI specified one.
            guard files.isExecutableFile(atPath: path) else {
                throw NSError(domain: "KanataFixture", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "KEYPATH_KANATA_PATH is not executable at \(path)"
                ])
            }
            return path
        }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path
        let candidates = [
            "\(root)/External/kanata/target/aarch64-apple-darwin/release/kanata",
            "/Applications/KeyPath.app/Contents/Library/KeyPath/Kanata Engine.app/Contents/MacOS/kanata",
            "/opt/homebrew/bin/kanata"
        ]
        guard let path = candidates.first(where: { files.isExecutableFile(atPath: $0) }) else {
            throw EngineMissing(description: "Build External/kanata or set KEYPATH_KANATA_PATH")
        }
        return path
    }
}

extension XCTestCase {
    func simulatorConfig(_ content: String) throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("test.kbd")
        try content.write(to: config, atomically: true, encoding: .utf8)
        return config.path
    }
}
