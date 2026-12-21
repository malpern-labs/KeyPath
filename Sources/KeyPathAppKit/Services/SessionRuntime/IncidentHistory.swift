import Foundation
import KeyPathCore

/// The parent is the only writer. No free-form field can carry typed text,
/// key codes, error strings, process identifiers, app names or configuration.
struct RuntimeIncident: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case historyTruncated, historyRepaired, enabled, appStarted, workerReady, workerFailed, workerExited, heartbeatLost
        case secureInput, largeBurst, outputOverrun, eraseBacklog, tapTimeout, tapDisabled, tapDisabledByUser
        case missingAccess, accessUnavailable, cooldown, retryLimitReached, recoveryBlocked, recoverySuperseded
        case captureRetry, secureInputRetry, wakeRetry, otherRetry, recoverySucceeded, recoveryFailed
    }

    let time: Date
    let kind: Kind
    let count: Int?

    static func failure(_ reason: String?, eraseBacklog: Bool) -> Kind {
        switch reason {
        case "output-queue-overrun": eraseBacklog ? .eraseBacklog : .outputOverrun
        case "tap-disabled-by-timeout": .tapTimeout
        case "tap-disabled-observed": .tapDisabled
        case "tap-disabled-by-user-input": .tapDisabledByUser
        default: .workerFailed
        }
    }
}

struct IncidentArchive: Sendable {
    /// Preserve decodable neighbors on a downgrade. Never carry unknown text forward.
    private struct Entry: Decodable {
        let incident: RuntimeIncident?

        init(from decoder: Decoder) {
            incident = try? RuntimeIncident(from: decoder)
        }
    }

    let directory: URL
    var file: URL {
        directory.appendingPathComponent("history.json")
    }

    static let lifetime: TimeInterval = 30 * 86400

    static let maximumBytes = 256 * 1024
    /// A compact record with a fixed category, ISO timestamp and Int fits in 128 bytes.
    static let maximumRecords = maximumBytes / 128

    func update(enabled: Bool, now: Date, adding event: RuntimeIncident? = nil) throws {
        let manager = FileManager.default
        // One serial writer owns this directory. Remove a leftover staging
        // file after a crash, including when the user has opted out.
        let temporary = directory.appendingPathComponent(".history.pending")
        if manager.fileExists(atPath: temporary.path) { try manager.removeItem(at: temporary) }
        let exists = manager.fileExists(atPath: file.path)
        guard enabled else {
            if exists { try manager.removeItem(at: file) }
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dataOnDisk = exists ? try Data(contentsOf: file) : nil
        let decoded = dataOnDisk.flatMap { try? decoder.decode([Entry].self, from: $0) }
        let previous = decoded?.compactMap(\.incident) ?? []
        let repaired = exists && decoded?.count != previous.count
        var entries = previous.filter { now.timeIntervalSince($0.time) < Self.lifetime }
        if repaired { entries.append(.init(time: now, kind: .historyRepaired, count: nil)) }
        if let event { entries.append(event) }
        let oversized = (dataOnDisk?.count ?? 0) > Self.maximumBytes
        if entries.count > Self.maximumRecords {
            // Keep the gap visible across repeated rotations without accumulating markers.
            entries = Array(entries.suffix(Self.maximumRecords - 1))
            entries.insert(.init(time: entries[0].time, kind: .historyTruncated, count: nil), at: 0)
        } else if !oversized, !repaired, event == nil, previous.count == entries.count {
            return
        }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(entries)
        guard data.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? manager.removeItem(at: temporary) }
        guard rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

@MainActor
enum IncidentHistory {
    static let preference = "KeyPath.keepIncidentHistory"
    private static let queue = DispatchQueue(label: "KeyPath.incident-history", qos: .utility)
    private static var maintenance: Timer?

    static func start() {
        guard !TestEnvironment.isRunningTests, maintenance == nil else { return }
        record(.appStarted)
        maintenance = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in record(nil) }
        }
    }

    static func record(_ kind: RuntimeIncident.Kind?, count: Int? = nil, clearing: Bool = false) {
        guard !TestEnvironment.isRunningTests else { return }
        let enabled = UserDefaults.standard.bool(forKey: preference)
        guard enabled || kind == nil || kind == .appStarted else { return }
        let archive = IncidentArchive(directory: AppPaths.logsDirectory.appendingPathComponent("Incidents"))
        let now = Date()
        let event = kind.map { RuntimeIncident(time: now, kind: $0, count: count) }
        let write: @Sendable () -> Void = {
            do {
                try archive.update(enabled: enabled, now: now, adding: event)
            } catch {
                AppLogger.shared.warn("[Incidents] Could not update local incident history")
            }
        }
        // Serialize explicit opt-out after any queued writes, even if quitting.
        if !enabled, clearing { queue.sync(execute: write) }
        else { queue.async(execute: write) }
    }
}
