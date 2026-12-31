import Darwin
import Foundation
import Synchronization

/// The keys a session worker holds down, kept where they outlive the worker.
///
/// A crashed worker cannot release its keys, so the app releases them from this
/// record. It must be current before each press is posted, on the thread that
/// receives keys. A file write there can wait on a busy disk until macOS
/// disables the tap and letters are lost. This is a shared mapping instead: an
/// update is a few memory stores, and the kernel keeps the page when the process
/// dies. It does not survive a power loss, and neither do held keys.
public final class SessionHeldKeyLedger {
    /// Word 0 marks the format. Word 1 counts updates, and its low bit names the
    /// current slot.
    private static let magic: UInt32 = 0x4B50_484C
    private static let slotWords = 1 + capacity
    private static let byteCount = (2 + 2 * slotWords) * MemoryLayout<UInt32>.size
    /// Every usage on the keyboard page.
    public static let capacity = 256

    /// The open file. Unlike the path, it can only be the one this worker made.
    public final class File: Sendable {
        private let descriptor: Int32
        private let url: URL
        /// Identifies this file in the worker's report, so recovery never trusts
        /// another file at the same path.
        public let id: UInt64

        fileprivate init(_ descriptor: Int32, at url: URL) throws {
            var info = stat()
            guard fstat(descriptor, &info) == 0 else {
                let code = errno
                close(descriptor)
                throw POSIXError(.init(rawValue: code) ?? .EIO)
            }
            self.descriptor = descriptor
            self.url = url
            id = info.st_ino
        }

        deinit { close(descriptor) }

        /// macOS deletes temporary files that look unused for days, and writes
        /// through a mapping need not update the date. Throws if the path no
        /// longer leads to this file, because then a crash would leave no record.
        public func keep() throws {
            var info = stat()
            guard futimes(descriptor, nil) == 0, lstat(url.path, &info) == 0 else {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
            guard info.st_ino == id else { throw POSIXError(.ESTALE) }
        }
    }

    public let file: File
    private let words: UnsafeMutablePointer<UInt32>

    /// The ledger lives in the launch's private directory, beside its report.
    public static func url(besideReport report: URL) -> URL {
        report.deletingLastPathComponent().appendingPathComponent("held-keys")
    }

    /// Fails if the file exists: a launch never adopts another worker's record.
    public init(creating url: URL) throws {
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        file = try File(descriptor, at: url)
        guard ftruncate(descriptor, off_t(Self.byteCount)) == 0,
              let memory = mmap(nil, Self.byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0),
              memory != MAP_FAILED
        else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        words = memory.bindMemory(to: UInt32.self, capacity: Self.byteCount / MemoryLayout<UInt32>.size)
        words[0] = Self.magic
    }

    deinit { munmap(words, Self.byteCount) }

    /// Fill the spare slot, then name it current. Dying at any point leaves
    /// either the previous record or this one, never a mixture.
    public func publish(_ usages: some Collection<UInt32>) {
        let next = words[1] &+ 1
        let slot = words + 2 + Int(next & 1) * Self.slotWords
        var count = 0
        for usage in usages.prefix(Self.capacity) {
            count += 1
            slot[count] = usage
        }
        slot[0] = UInt32(count)
        atomicThreadFence()
        words[1] = next
        atomicThreadFence()
    }

    /// The app's view of a worker's ledger. Once open, it reads that same file
    /// even if the path is deleted or replaced.
    final class Reader {
        let id: UInt64
        private let descriptor: Int32

        /// Nil unless the file at `url` is the one the worker reported as its own.
        init?(url: URL, id: UInt64) {
            let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { return nil }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_ino == id else {
                close(descriptor)
                return nil
            }
            self.descriptor = descriptor
            self.id = id
        }

        deinit { close(descriptor) }

        /// Nil when the record is damaged, so the caller can use the report's own.
        var heldUsages: [UInt32]? {
            SessionHeldKeyLedger.heldUsages {
                var data = Data(count: byteCount)
                let count = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, byteCount, 0) }
                return count == byteCount ? data : nil
            }
        }
    }

    static func heldUsages(copy: () -> Data?) -> [UInt32]? {
        // A live worker may reuse the slot while it is copied. The count then
        // differs afterwards, so copy again. A dead worker's never changes.
        for _ in 0 ..< 8 {
            guard let first = snapshot(copy()) else { return nil }
            if snapshot(copy())?.update == first.update { return first.held }
        }
        return nil
    }

    private static func snapshot(_ data: Data?) -> (update: UInt32, held: [UInt32])? {
        guard let data, data.count == byteCount else { return nil }
        return data.withUnsafeBytes { bytes in
            func word(_ index: Int) -> UInt32 {
                bytes.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
            }
            guard word(0) == magic else { return nil }
            let slot = 2 + Int(word(1) & 1) * slotWords
            let count = Int(word(slot))
            guard count <= capacity else { return nil }
            let held = (0 ..< count).map { word(slot + 1 + $0) }
            // A key that could never be posted cannot be released, so the record is damaged.
            guard held.allSatisfy({ SessionKeyMap.outputKeyCode(forUsage: $0) != nil }) else { return nil }
            return (word(1), held)
        }
    }

    private func atomicThreadFence() {
        Synchronization.atomicMemoryFence(ordering: .sequentiallyConsistent)
    }
}
