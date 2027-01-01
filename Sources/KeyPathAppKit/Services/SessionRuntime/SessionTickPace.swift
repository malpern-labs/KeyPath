import Foundation

/// How often the worker looks for output. Output follows input, so nobody
/// waits for a fast timer while no key is in play, and that timer was most of
/// the worker's idle CPU. An action sent from the app, such as a click on the
/// on-screen keyboard, can wait up to `quietInterval`.
struct SessionTickPace {
    static let busyInterval: TimeInterval = 0.005
    static let quietInterval: TimeInterval = 0.025
    /// Long enough that ordinary pauses in typing keep the fast pace.
    static let settleNanos: UInt64 = 1_000_000_000

    private(set) var isSlow = false
    private var lastActivity: UInt64 = 0

    /// Returns whether the next tick was scheduled slowly and must be brought forward.
    mutating func noteActivity(now: UInt64) -> Bool {
        lastActivity = now
        defer { isSlow = false }
        return isSlow
    }

    /// The wait before the next tick, or nil to keep the timer's own fast pace.
    /// `isQuiet` is asked only after the pause, and a pending hold, sequence or
    /// other timed state must answer false.
    mutating func slowInterval(now: UInt64, isQuiet: () -> Bool) -> TimeInterval? {
        isSlow = now &- lastActivity >= Self.settleNanos && isQuiet()
        return isSlow ? Self.quietInterval : nil
    }
}
