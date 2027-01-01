import CryptoKit
import Darwin
import Foundation
import Synchronization

/// FIFO admission within one service, plus a process-safe lease for its config
/// directory. Owns no persistence/UI state; trusted nested work uses a permit.
package actor ConfigurationOperationGate {
    package struct Permit: Sendable {
        fileprivate let owner: UUID
        fileprivate let operation: UUID

        /// Identifies one admitted root operation without exposing the gate owner.
        /// Consumers use this only to avoid repeating preparation work for trusted
        /// nested calls that carry the same permit.
        package var operationID: UUID {
            operation
        }
    }

    package enum Failure: LocalizedError {
        case uninstalling
        case recursiveOperation
        case invalidPermit
        case fileLock(String, Int32)
        case invalidLockFile

        package var errorDescription: String? {
            switch self {
            case .uninstalling:
                String(localized: "KeyPath is uninstalling; configuration changes are paused.")
            case .recursiveOperation:
                String(localized: "An operation callback cannot recursively save or restore through the same configuration service.")
            case .invalidPermit:
                String(localized: "The configuration operation permit is no longer active.")
            case let .fileLock(operation, code):
                String(localized: "Configuration operation lock \(operation) failed (errno \(String(code))).")
            case .invalidLockFile:
                String(localized: "The configuration operation lock is not a regular file.")
            }
        }
    }

    @TaskLocal private static var activeOperations: Set<UUID> = []
    @TaskLocal private static var fileLeases: [FileLease] = []
    private let configurationDirectory: URL?
    private let owner = UUID()
    private var uninstalling = false
    private var pendingOperations = 0
    private var uninstallWaiters: [CheckedContinuation<Void, Never>] = []
    private var active: Permit?
    /// Everyone admitted or waiting, in the order they asked. The first has the turn.
    private var line: [UUID] = []
    /// For a test that has to know a change has taken its place.
    package var placesTaken: Int {
        line.count
    }

    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    package init(configurationDirectory: URL? = nil) {
        self.configurationDirectory = configurationDirectory
    }

    /// Keep locks in user-owned state, not a possibly read-only config parent.
    /// Never unlink at operation end; waiters must keep one inode even on restore.
    package nonisolated static func lockFileURL(for directory: URL) -> URL {
        let canonical = directory.standardizedFileURL.resolvingSymlinksInPath()
        var ancestor = canonical
        while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
            ancestor = ancestor.deletingLastPathComponent()
        }
        let caseSensitive = try? ancestor.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        var path = canonical.path.precomposedStringWithCanonicalMapping
        if caseSensitive == false { path = path.lowercased() }
        let key = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return AppPaths.applicationSupportDirectory
            .appendingPathComponent("ConfigurationLocks", isDirectory: true)
            .appendingPathComponent("\(key).lock")
    }

    /// Reset only: rename a lock file this user can never open, such as one left by
    /// a root process, so the next open creates a usable one. A lock that opens,
    /// held or not, is left alone. A root process could still hold one that does not
    /// open. That cannot be detected, and refusing would leave no way out.
    package nonisolated static func setAsideUnusableLock(at url: URL) throws {
        let descriptor = Darwin.open(url.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if descriptor >= 0 {
            defer { Darwin.close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT != S_IFREG else { return }
        } else if ![EACCES, EPERM, ELOOP, EISDIR, ENXIO, EOPNOTSUPP].contains(errno) {
            return
        }
        try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("set-aside-\(UUID().uuidString)"))
        AppLogger.shared.log("📦 [ConfigurationOperationGate] Set aside unusable lock \(url.lastPathComponent)")
    }

    /// Reject queued/new writes, then wait for the admitted writer to settle.
    /// Remains closed through successful uninstall and application termination.
    package func suspendForUninstall() async {
        uninstalling = true
        guard pendingOperations > 0 else { return }
        await withCheckedContinuation { uninstallWaiters.append($0) }
    }

    package func resumeAfterFailedUninstall() {
        uninstalling = false
    }

    package func withOperation<Result: Sendable>(
        using permit: Permit? = nil,
        _ operation: @Sendable (Permit) async throws -> Result
    ) async throws -> Result {
        if let permit {
            guard permit.owner == owner, permit.operation == active?.operation else {
                throw Failure.invalidPermit
            }
            return try await operation(permit)
        }
        guard !uninstalling else { throw Failure.uninstalling }
        // Count before the first suspension: opening a file lease itself creates
        // user-state directories, so uninstall must drain that work as well.
        pendingOperations += 1
        defer {
            pendingOperations -= 1
            if pendingOperations == 0 {
                let waiters = uninstallWaiters
                uninstallWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume()
                }
            }
        }
        try Task.checkCancellation()
        if let active, Self.activeOperations.contains(active.operation) {
            throw Failure.recursiveOperation
        }
        // Take a place before the first suspension. Opening the lease takes a varying time,
        // and a later save that opened its own faster used to go first.
        let place = UUID()
        line.append(place)
        defer { leaveLine(place) }
        // Check inherited directory ownership before waiting for a turn:
        // this service's current operation may itself be waiting for the callback owner's lease.
        let lease: FileLease? = if let configurationDirectory {
            try await FileLease.open(directory: configurationDirectory)
        } else {
            nil
        }
        defer { lease?.release() }
        if let lease {
            // File identity also catches case and symlink aliases across service instances.
            guard !Self.fileLeases.contains(where: { $0.identity == lease.identity && $0.isActive }) else {
                throw Failure.recursiveOperation
            }
        }
        let admitted = await turn(of: place)
        // Cancelled waiters retain their FIFO place, then leave without mutation.
        guard !uninstalling else { throw Failure.uninstalling }
        try Task.checkCancellation()
        try await lease?.acquire()
        try Task.checkCancellation()
        var context = Self.activeOperations
        context.insert(admitted.operation)
        let leases = Self.fileLeases + (lease.map { [$0] } ?? [])
        return try await Self.$activeOperations.withValue(context) {
            try await Self.$fileLeases.withValue(leases) {
                try await operation(admitted)
            }
        }
    }

    private func turn(of place: UUID) async -> Permit {
        if line.first != place {
            await withCheckedContinuation { waiters[place] = $0 }
        }
        let permit = Permit(owner: owner, operation: place)
        active = permit
        return permit
    }

    /// Ends the turn, or gives up the place of one that never had it.
    private func leaveLine(_ place: UUID) {
        let hadTurn = line.first == place
        line.removeAll { $0 == place }
        guard hadTurn else { return }
        active = nil
        // The next may still be opening its lease. It then finds itself first.
        if let next = line.first { waiters.removeValue(forKey: next)?.resume() }
    }

    private final nonisolated class FileLease: Sendable {
        struct Identity: Equatable, Sendable {
            let device: dev_t
            let inode: ino_t
        }

        let identity: Identity
        private let descriptor: Mutex<Int32?>

        private init(descriptor: Int32, identity: Identity) {
            self.descriptor = Mutex(descriptor)
            self.identity = identity
        }

        var isActive: Bool {
            descriptor.withLock { $0 != nil }
        }

        private static let ioQueue = DispatchQueue(label: "com.keypath.configuration-operation-lock", qos: .utility, attributes: .concurrent)

        static func open(directory: URL) async throws -> FileLease {
            try await withCheckedThrowingContinuation { continuation in
                ioQueue.async {
                    do {
                        try continuation.resume(returning: openFile(directory: directory))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        private static func openFile(directory: URL) throws -> FileLease {
            let url = ConfigurationOperationGate.lockFileURL(for: directory)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = Darwin.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { throw Failure.fileLock("open", errno) }
            do {
                var info = stat()
                guard fstat(fd, &info) == 0 else { throw Failure.fileLock("stat", errno) }
                guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.invalidLockFile }
                return FileLease(descriptor: fd, identity: Identity(device: info.st_dev, inode: info.st_ino))
            } catch {
                Darwin.close(fd)
                throw error
            }
        }

        func acquire() async throws {
            guard let fd = descriptor.withLock({ $0 }) else { throw Failure.invalidPermit }
            while true {
                try Task.checkCancellation()
                if flock(fd, LOCK_EX | LOCK_NB) == 0 { return }
                let code = errno
                if code == EINTR { continue }
                guard code == EWOULDBLOCK || code == EAGAIN else { throw Failure.fileLock("acquire", code) }
                // Never block the main actor or a serial file-I/O queue while waiting.
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        func release() {
            let fd = descriptor.withLock { value in
                let previous = value
                value = nil
                return previous
            }
            guard let fd else { return }
            flock(fd, LOCK_UN)
            Darwin.close(fd)
        }

        deinit { release() }
    }
}
