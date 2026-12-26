import Foundation
import KeyPathCore

/// Service for running keyboard simulations using the bundled kanata-simulator binary.
/// This actor provides an async interface to:
/// 1. Generate simulation input files from key tap sequences
/// 2. Invoke the kanata-simulator CLI with the user's config
/// 3. Parse JSON output into structured SimulationResult
package actor SimulatorService {
    private let simulatorPath: String
    private let fileManager: FileManager
    /// Injectable feature-flag check. Defaults to the persisted flag; tests inject a
    /// constant so simulator integration tests never depend on process-global
    /// UserDefaults state that other test classes may mutate (#896).
    private let simulatorEnabled: @Sendable () -> Bool

    package init(
        simulatorPath: String? = nil,
        fileManager: FileManager = Foundation.FileManager(),
        simulatorEnabled: @escaping @Sendable () -> Bool = { FeatureFlags.simulatorAndVirtualKeysEnabled }
    ) {
        self.simulatorPath = simulatorPath ?? WizardSystemPaths.bundledSimulatorPath
        self.fileManager = fileManager
        self.simulatorEnabled = simulatorEnabled
    }

    // MARK: - Public API

    /// Run simulation with a sequence of key taps
    /// - Parameters:
    ///   - taps: Key taps to simulate (each tap = press + delay + release)
    ///   - configPath: Path to the kanata config file
    /// - Returns: Parsed simulation result with events, layers, and timing
    package func simulate(
        taps: [SimulatorKeyTap],
        configPath: String
    ) async throws -> SimulationResult {
        guard simulatorEnabled() else {
            throw SimulatorError.featureDisabled
        }
        guard !taps.isEmpty else {
            return SimulationResult(events: [], finalLayer: nil, durationMs: 0)
        }

        // Verify simulator exists
        guard fileManager.fileExists(atPath: simulatorPath) else {
            throw SimulatorError.simulatorNotFound
        }

        // Verify config exists
        guard fileManager.fileExists(atPath: configPath) else {
            throw SimulatorError.configNotFound(configPath)
        }

        // 1. Generate sim.txt content
        let simContent = generateSimContent(from: taps)

        // 2. Write to temp file
        let tempDir = fileManager.temporaryDirectory
        let simFile = tempDir.appendingPathComponent("keypath-sim-\(UUID().uuidString).txt")
        try simContent.write(to: simFile, atomically: true, encoding: .utf8)
        defer { try? fileManager.removeItem(at: simFile) }

        // 3. Invoke simulator CLI
        let jsonData = try await runSimulator(
            configPath: configPath,
            simFilePath: simFile.path
        )

        // 4. Parse JSON output
        do {
            return try JSONDecoder().decode(SimulationResult.self, from: jsonData)
        } catch {
            let jsonString = String(data: jsonData, encoding: .utf8) ?? "<binary>"
            throw SimulatorError.invalidJSON("Failed to parse: \(error.localizedDescription)\nOutput: \(jsonString.prefix(500))")
        }
    }

    /// Run simulation with raw sim.txt content
    /// - Parameters:
    ///   - simContent: Raw simulation content (e.g., "d:a t:50 u:a").
    ///     Prepend "ls:layername " to start in a specific layer.
    ///   - configPath: Path to the kanata config file
    package func simulateRaw(
        simContent: String,
        configPath: String
    ) async throws -> SimulationResult {
        guard simulatorEnabled() else {
            throw SimulatorError.featureDisabled
        }
        guard fileManager.fileExists(atPath: simulatorPath) else {
            throw SimulatorError.simulatorNotFound
        }

        let tempDir = fileManager.temporaryDirectory
        let simFile = tempDir.appendingPathComponent("keypath-sim-\(UUID().uuidString).txt")
        try simContent.write(to: simFile, atomically: true, encoding: .utf8)
        defer { try? fileManager.removeItem(at: simFile) }

        let jsonData = try await runSimulator(
            configPath: configPath,
            simFilePath: simFile.path
        )

        return try JSONDecoder().decode(SimulationResult.self, from: jsonData)
    }

    // MARK: - Sim Content Generation

    /// Generate sim.txt content from key taps
    /// Format: "d:key t:delay u:key" for each tap
    package func generateSimContent(from taps: [SimulatorKeyTap]) -> String {
        taps.map { tap in
            // Each tap = press, wait, release
            "d:\(tap.kanataKey) t:\(tap.delayAfterMs) u:\(tap.kanataKey)"
        }.joined(separator: " ")
    }

    // MARK: - Process Execution

    private func runSimulator(
        configPath: String,
        simFilePath: String
    ) async throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: simulatorPath)

        let args = ["-c", configPath, "-s", simFilePath, "--json"]
        process.arguments = args

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        // Not waitUntilExit: it can hang when an await has moved us to another thread.
        let (exits, exited) = AsyncStream.makeStream(of: Int32.self)
        process.terminationHandler = {
            exited.yield($0.terminationStatus)
            exited.finish()
        }
        try process.run()
        // Read while it runs: a full pipe would stop the engine from ever finishing.
        async let output = Self.readToEnd(stdout.fileHandleForReading)
        async let errors = Self.readToEnd(stderr.fileHandleForReading)
        let (data, errorData) = await (output, errors)
        let status = await exits.first { _ in true } ?? -1

        guard status == 0 else {
            let errorOutput = String(data: errorData, encoding: .utf8) ?? ""
            throw SimulatorError.processFailedWithCode(
                Int(status),
                errorOutput.isEmpty ? "No error output" : errorOutput
            )
        }
        return data
    }

    private static func readToEnd(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: handle.readDataToEndOfFile())
            }
        }
    }
}

// MARK: - Testing Support

package extension SimulatorService {
    /// Create a service with a custom simulator path (for testing).
    /// Keeps the simulator enabled independently of scoped test overrides.
    static func forTesting(simulatorPath: String) -> SimulatorService {
        SimulatorService(simulatorPath: simulatorPath, simulatorEnabled: { true })
    }
}
