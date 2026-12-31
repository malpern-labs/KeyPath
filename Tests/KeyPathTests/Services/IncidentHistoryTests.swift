@testable import KeyPathAppKit
import KeyPathCore
import XCTest

final class IncidentHistoryTests: XCTestCase {
    private func withArchive(_ body: (IncidentArchive, Date) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(IncidentArchive(directory: directory), Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testSizeLimitKeepsNewestAndMarksGapEvenDuringMaintenance() throws {
        try withArchive { archive, now in
            try FileManager.default.createDirectory(at: archive.directory, withIntermediateDirectories: true)
            let limit = IncidentArchive.maximumRecords
            let rows = (0 ..< limit * 3).map {
                RuntimeIncident(time: now, kind: .recoverySuperseded, count: Int.max - $0)
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let seed = try encoder.encode(rows)
            XCTAssertGreaterThan(seed.count, IncidentArchive.maximumBytes)
            try seed.write(to: archive.file)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            for step in 0 ... 3 {
                let event = RuntimeIncident(time: now, kind: .captureRetry, count: step)
                try archive.update(enabled: true, now: now, adding: step == 0 ? nil : event)
                let data = try Data(contentsOf: archive.file)
                XCTAssertLessThanOrEqual(data.count, 256 * 1024)
                let saved = try decoder.decode([RuntimeIncident].self, from: data)
                XCTAssertEqual(saved.count, limit)
                XCTAssertEqual(saved.first?.kind, .historyTruncated)
                XCTAssertEqual(saved.filter { $0.kind == .historyTruncated }.count, 1)
                XCTAssertEqual(saved[1], rows[rows.count - limit + 1 + step])
                XCTAssertEqual(saved.last, step == 0 ? rows.last : event)
            }
        }
    }

    func testOffDoesNotCreateFilesAndClearsPreviousHistory() throws {
        try withArchive { archive, now in
            let event = RuntimeIncident(time: now, kind: .secureInput, count: nil)
            try archive.update(enabled: false, now: now, adding: event)
            XCTAssertFalse(FileManager.default.fileExists(atPath: archive.directory.path))
            try archive.update(enabled: true, now: now, adding: event)
            XCTAssertTrue(FileManager.default.fileExists(atPath: archive.file.path))
            try Data("interrupted".utf8).write(to: archive.directory.appendingPathComponent(".history.pending"))
            try archive.update(enabled: false, now: now)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: archive.directory.path).isEmpty)
        }
    }

    func testPruningWithoutNewEventsUsesThirtyDayBoundary() throws {
        try withArchive { archive, now in
            for offset in [0, 1] {
                let date = now.addingTimeInterval(Double(offset))
                try archive.update(enabled: true, now: date, adding: .init(time: date, kind: .workerReady, count: nil))
            }
            let cutoff = now.addingTimeInterval(30 * 86400)
            try archive.update(enabled: true, now: cutoff)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let entries = try decoder.decode([RuntimeIncident].self, from: Data(contentsOf: archive.file))
            XCTAssertEqual(entries, [.init(time: now.addingTimeInterval(1), kind: .workerReady, count: nil)])
            try archive.update(enabled: true, now: cutoff.addingTimeInterval(1))
            XCTAssertTrue(try decoder.decode([RuntimeIncident].self, from: Data(contentsOf: archive.file)).isEmpty)
        }
    }

    func testArchiveAcceptsOnlyFixedCategoriesAndCounts() throws {
        try withArchive { archive, now in
            let secret = UUID().uuidString
            for kind in [RuntimeIncident.failure(secret, eraseBacklog: false), .captureRetry, .recoverySucceeded] {
                try archive.update(enabled: true, now: now, adding: .init(time: now, kind: kind, count: 1))
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: archive.file.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
            let data = try Data(contentsOf: archive.file)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(secret))
            let records = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            XCTAssertEqual(records.compactMap { $0["kind"] as? String }, ["workerFailed", "captureRetry", "recoverySucceeded"])
            XCTAssertTrue(records.allSatisfy { Set($0.keys) == ["kind", "count", "time"] })
        }
    }

    func testSecureInputRecordsOnlyABundleIdentifier() throws {
        try withArchive { archive, now in
            let secret = "typed text \(UUID().uuidString)"
            let long = String(repeating: "a", count: 129)
            for (kind, app) in [(RuntimeIncident.Kind.secureInput, "com.example.Vault"), (.secureInput, secret),
                                (.secureInput, long), (.secureInput, ""), (.workerFailed, "com.example.Vault")]
            {
                try archive.update(enabled: true, now: now, adding: .init(time: now, kind: kind, count: nil, app: app))
            }
            let data = try Data(contentsOf: archive.file)
            let records = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            XCTAssertEqual(records.map { $0["app"] as? String }, ["com.example.Vault", nil, nil, nil, nil])

            // A file from an older version has no app; an edited one can hold anything.
            let edited = records.prefix(2).enumerated().map { index, row in
                index == 0 ? row.filter { $0.key != "app" } : row.merging(["app": secret]) { $1 }
            }
            try JSONSerialization.data(withJSONObject: edited).write(to: archive.file)
            let event = RuntimeIncident(time: now, kind: .workerReady, count: nil)
            try archive.update(enabled: true, now: now, adding: event)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let rewritten = try Data(contentsOf: archive.file)
            let plain = RuntimeIncident(time: now, kind: .secureInput, count: nil)
            XCTAssertEqual(try decoder.decode([RuntimeIncident].self, from: rewritten), [plain, plain, event])
            XCTAssertFalse(String(decoding: rewritten, as: UTF8.self).contains(secret))
        }
    }

    func testRecordsWithLongAppNamesStayWithinTheSizeLimitAndKeepTheNewest() throws {
        try withArchive { archive, now in
            try FileManager.default.createDirectory(at: archive.directory, withIntermediateDirectories: true)
            let app = String(repeating: "a", count: 128)
            let rows = (0 ..< IncidentArchive.maximumRecords).map { RuntimeIncident(time: now, kind: .secureInput, count: $0, app: app) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(rows).write(to: archive.file)
            let event = RuntimeIncident(time: now, kind: .secureInput, count: nil, app: "com.example.Vault")
            try archive.update(enabled: true, now: now, adding: event)
            let data = try Data(contentsOf: archive.file)
            XCTAssertLessThanOrEqual(data.count, IncidentArchive.maximumBytes)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let saved = try decoder.decode([RuntimeIncident].self, from: data)
            XCTAssertEqual(saved.first?.kind, .historyTruncated)
            XCTAssertEqual(saved.filter { $0.kind == .historyTruncated }.count, 1)
            XCTAssertEqual(saved.last, event)
            XCTAssertGreaterThan(saved.count, 1000)
        }
    }

    func testUnknownAndDamagedRecordsDoNotBlockFutureWritesOrExpiry() throws {
        try withArchive { archive, now in
            try archive.update(enabled: true, now: now, adding: .init(time: now, kind: .secureInput, count: nil))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let data = try Data(contentsOf: archive.file)
            var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            try rows.append(["kind": UUID().uuidString, "time": XCTUnwrap(rows[0]["time"])])
            try JSONSerialization.data(withJSONObject: rows).write(to: archive.file)
            try archive.update(enabled: true, now: now)
            var saved = try decoder.decode([RuntimeIncident].self, from: Data(contentsOf: archive.file))
            XCTAssertEqual(saved.map(\.kind), [.secureInput, .historyRepaired])
            try Data("[".utf8).write(to: archive.file)
            try archive.update(enabled: true, now: now, adding: .init(time: now, kind: .secureInputRetry, count: nil))
            saved = try decoder.decode([RuntimeIncident].self, from: Data(contentsOf: archive.file))
            XCTAssertEqual(saved.map(\.kind), [.historyRepaired, .secureInputRetry])
        }
    }

    func testEraseLimitIsDistinguishedFromGeneralOverrun() {
        var drain = SessionOutputDrain()
        for _ in 0 ..< SessionOutputDrain.eraseLimit {
            XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 7, usage: 42)), .forward)
        }
        XCTAssertEqual(drain.admit(.init(value: 1, usagePage: 7, usage: 76)), .stop)
        XCTAssertEqual(drain.eraseCount, 4)
        XCTAssertEqual(RuntimeIncident.failure("output-queue-overrun", eraseBacklog: drain.eraseBlocked), .eraseBacklog)
        drain.observedEmpty()
        XCTAssertEqual(RuntimeIncident.failure("output-queue-overrun", eraseBacklog: drain.eraseBlocked), .outputOverrun)
    }
}
