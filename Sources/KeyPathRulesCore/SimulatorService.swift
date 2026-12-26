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
    private let slots: SimulatorSlots

    package init(
        simulatorPath: String? = nil,
        fileManager: FileManager = Foundation.FileManager(),
        slots: SimulatorSlots = .shared,
        simulatorEnabled: @escaping @Sendable () -> Bool = { FeatureFlags.simulatorAndVirtualKeysEnabled }
    ) {
        self.simulatorPath = simulatorPath ?? WizardSystemPaths.bundledSimulatorPath
        self.fileManager = fileManager
        self.slots = slots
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

        // 2. Run it
        let jsonData = try await run(simContent: simContent, configPath: configPath)

        // 3. Parse JSON output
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

        let jsonData = try await run(simContent: simContent, configPath: configPath)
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

    /// The only way to start the simulator, so every run counts against the limit.
    private func run(simContent: String, configPath: String) async throws -> Data {
        try await slots.acquire()
        let result: Result<Data, Error>
        do {
            let simFile = fileManager.temporaryDirectory.appendingPathComponent("keypath-sim-\(UUID().uuidString).txt")
            defer { try? fileManager.removeItem(at: simFile) }
            try simContent.write(to: simFile, atomically: true, encoding: .utf8)
            result = try await .success(runSimulator(configPath: configPath, simFilePath: simFile.path))
        } catch {
            result = .failure(error)
        }
        await slots.release()
        return try result.get()
    }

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

/// How many simulators may run at once.
///
/// Drawing one layer simulates about 77 keys, and each run holds several open
/// files. macOS gives an app 256. Without a limit, a few rule changes in a row
/// used them all up; KeyPath then could not read the engine's report, took the
/// engine for dead and stopped remapping.
package actor SimulatorSlots {
    package static let shared = SimulatorSlots(limit: 8)

    private var free: Int
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    package init(limit: Int) {
        free = limit
    }

    /// Throws without taking a slot when the caller is cancelled while it waits.
    func acquire() async throws {
        try Task.checkCancellation()
        if free > 0 {
            free -= 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiting.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.abandon(id) }
        }
    }

    /// Hands the slot straight to the next caller, if one is waiting.
    func release() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().continuation.resume() }
    }

    private func abandon(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

// MARK: - Testing Support

package extension SimulatorService {
    /// Create a service with a custom simulator path (for testing).
    /// Keeps the simulator enabled independently of scoped test overrides.
    static func forTesting(simulatorPath: String, slots: SimulatorSlots = SimulatorSlots(limit: 8)) -> SimulatorService {
        SimulatorService(simulatorPath: simulatorPath, slots: slots, simulatorEnabled: { true })
    }
}
