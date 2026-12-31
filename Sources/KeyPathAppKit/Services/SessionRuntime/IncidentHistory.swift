import Foundation
import KeyPathCore

/// The parent is the only writer. No field can carry typed text, key codes,
/// error strings, process identifiers or configuration. `app` holds only the
/// bundle identifier of the app that macOS says is using Secure Input.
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
    let app: String?

    init(time: Date, kind: Kind, count: Int?, app: String? = nil) {
        self.time = time
        self.kind = kind
        self.count = count
        self.app = kind == .secureInput ? app.flatMap(Self.bundleIdentifier) : nil
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(time: values.decode(Date.self, forKey: .time), kind: values.decode(Kind.self, forKey: .kind),
                      count: values.decodeIfPresent(Int.self, forKey: .count), app: values.decodeIfPresent(String.self, forKey: .app))
    }

    /// Anything that is not a plain, short bundle identifier is left out.
    private static func bundleIdentifier(_ value: String) -> String? {
        let isPlain = value.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"),
                 UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "_"): true
            default: false
            }
        }
        return isPlain && (1 ... 128).contains(value.utf8.count) ? value : nil
    }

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
    /// One that names an app can be longer, so `update` also trims to `maximumBytes`.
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
        var data = try encoder.encode(entries)
        while data.count > Self.maximumBytes, entries.count > 2 {
            entries = Array(entries.suffix(entries.count * 9 / 10))
            entries[0] = .init(time: entries[0].time, kind: .historyTruncated, count: nil)
            data = try encoder.encode(entries)
        }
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

    static func record(_ kind: RuntimeIncident.Kind?, count: Int? = nil, app: String? = nil, clearing: Bool = false) {
        guard !TestEnvironment.isRunningTests else { return }
        let enabled = UserDefaults.standard.bool(forKey: preference)
        guard enabled || kind == nil || kind == .appStarted else { return }
        let archive = IncidentArchive(directory: AppPaths.logsDirectory.appendingPathComponent("Incidents"))
        let now = Date()
        let event = kind.map { RuntimeIncident(time: now, kind: $0, count: count, app: app) }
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
