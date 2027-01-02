import KeyPathCore

/// The packs a page turned off to make room for its own, until that one is on or they are back.
/// The window controller makes it and says when the page is gone, so a question the page can no
/// longer ask, or was asking when it closed, counts as Cancel.
@MainActor
final class PackSwitch {
    /// The page's edits, and what its closing puts back, in order.
    let queue = PackEditQueue()
    private let undo: (PackChange) async throws -> PackChange?
    private let tellWithoutPage: (String) -> Void
    private var replaced: PackChange?
    private var waitingOptions: (@MainActor () async -> Void)?
    private(set) var pageIsOpen = true
    private(set) var isAsking = false

    /// - Parameters:
    ///   - undo: Returns nil when newer changes were kept instead. Throws CancellationError for a
    ///     failure the person has already been told of.
    ///   - tellWithoutPage: Shows a message in a window of its own.
    init(undo: @escaping (PackChange) async throws -> PackChange?, tellWithoutPage: @escaping (String) -> Void) {
        self.undo = undo
        self.tellWithoutPage = tellWithoutPage
    }

    /// Messages go to the page while there is one.
    func tell(_ message: String, onPage: (String) -> Void) {
        pageIsOpen ? onPage(message) : tellWithoutPage(message)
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

    /// The pack is not turned on after all. Returns what to tell the person, if anything.
    /// After a failure the packs are still recorded, so the next Cancel or Undo can bring them back.
    func cancel() async -> String? {
        isAsking = false
        guard let replaced else { return nil }
        do {
            let undone = try await undo(replaced)
            self.replaced = nil
            return undone == nil ? String(localized: "Could not undo this change. Your current rules were kept.") : nil
        } catch {
            AppLogger.shared.error("❌ [PackSwitch] Could not put the replaced packs back: \(error)")
            return error is CancellationError ? nil : error.localizedDescription
        }
    }

    /// Show a question whose answer goes to `answered` or `cancel`.
    func ask(_ show: () -> Void) async -> String? {
        guard pageIsOpen else { return await cancel() }
        isAsking = true
        show()
        return nil
    }

    /// An option chosen on a pack that can't turn on without an answer. It waits here, not in the
    /// question, because one question can follow another.
    private func wait(toSave option: @escaping @MainActor () async -> Void) {
        let earlier = waitingOptions
        waitingOptions = {
            await earlier?()
            await option()
        }
    }

    enum OptionOutcome { case waits, save, drop }

    /// What becomes of an option once its pack was asked to turn on. While a question is open it waits.
    func settle(isOn: Bool, _ option: @escaping @MainActor () async -> Void) -> OptionOutcome {
        guard !isAsking else {
            wait(toSave: option)
            return .waits
        }
        return isOn ? .save : .drop
    }

    /// The options that waited, to save or to drop. Nil when there are none.
    func takeWaitingOptions() -> (@MainActor () async -> Void)? {
        defer { waitingOptions = nil }
        return waitingOptions
    }

    func answered() {
        isAsking = false
    }

    /// Returns when everything the page began is done, its packs put back included.
    @discardableResult
    func pageClosed() -> Task<Void, Never> {
        pageIsOpen = false
        guard isAsking else { return queue.add {} }
        return queue.add { [self] in
            if let message = await cancel() { tellWithoutPage(message) }
        }
    }
}
