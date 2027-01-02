import Foundation

/// How long a test waits for something that always comes. It only ends a test that hangs: on a busy Mac,
/// work that starts at once has taken 15 seconds, and a shorter limit fails code that is right.
let hangLimit: TimeInterval = 60

/// Waits for something that always comes. Counting turns instead gives up early on a busy Mac.
@discardableResult
func waitUntil(
    isolation _: isolated (any Actor)? = #isolation,
    _ done: () async -> Bool
) async -> Bool {
    let end = ContinuousClock.now + .seconds(hangLimit)
    var turns = 0
    while await !done() {
        guard end > .now else { return false }
        turns += 1
        if turns < 1000 { await Task.yield() } else { try? await Task.sleep(for: .milliseconds(1)) }
    }
    return true
}
