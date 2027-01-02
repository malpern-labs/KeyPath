import KeyPathCore

/// The packs a page turned off to make room for its own, until that one is on or they are back.
/// The window controller makes it and says when the page is gone, so a question the page can no
/// longer ask, or was asking when it closed, counts as Cancel.
@MainActor
final class PackSwitch {
    /// The page's edits, and what its closing puts back, in order.
    let queue = PackEditQueue()
    private let undo: (PackChange) async throws -> PackChange?
    private var replaced: PackChange?
    private var pageIsOpen = true
    private var isAsking = false

    /// - Parameter undo: Returns nil when newer changes were kept instead.
    init(undo: @escaping (PackChange) async throws -> PackChange?) {
        self.undo = undo
    }

    /// Call after each pack is turned off.
    func madeRoom(_ change: PackChange) {
        replaced = change.following(replaced)
    }

    /// The pack is on. Returns the whole switch, so that one Undo goes back past all of it.
    func finish(_ change: PackChange) -> PackChange {
        defer { replaced = nil }
        return change.following(replaced)
    }

    enum PutBack { case done, keptNewerChanges }

    /// The pack is not turned on after all.
    @discardableResult
    func cancel() async throws -> PutBack {
        isAsking = false
        guard let replaced else { return .done }
        self.replaced = nil
        return try await undo(replaced) == nil ? .keptNewerChanges : .done
    }

    /// Show a question whose answer goes to `answered` or `cancel`.
    func ask(_ show: () -> Void) async throws -> PutBack {
        guard pageIsOpen else { return try await cancel() }
        isAsking = true
        show()
        return .done
    }

    func answered() {
        isAsking = false
    }

    func pageClosed() {
        pageIsOpen = false
        guard isAsking else { return }
        queue.add { [self] in
            do {
                try await cancel()
            } catch {
                AppLogger.shared.error("❌ [PackSwitch] Could not put the replaced packs back: \(error)")
            }
        }
    }
}
