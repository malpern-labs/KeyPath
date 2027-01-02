import Foundation

/// What a page showed when an option was chosen on it, for when the option has its turn.
struct PackOption {
    let packWasOn: Bool
    let rulesWereOn: Bool

    /// The first option chosen on a pack that is off turns it on. One chosen while it was on
    /// never does: if the pack is off by then, it was switched off later.
    func turnsPackOn(isOn: Bool) -> Bool {
        !isOn && !packWasOn
    }

    /// The rules this option needs to find on, or it is dropped. A clash can turn a pack's rules
    /// off and leave the pack on; an option chosen then turns them back on, as it always has.
    func rulesThatMustBeOn(_ rules: UUID?) -> UUID? {
        packWasOn && !rulesWereOn ? nil : rules
    }
}

/// Runs a page's edits one at a time, in the order they were made. Two quick choices on a
/// pack that is off would otherwise both turn it on.
@MainActor
final class PackEditQueue {
    private var last: Task<Void, Never>?

    func run(_ edit: @escaping @MainActor () async -> Void) async {
        await add(edit).value
    }

    /// Takes a place now, without waiting for the turn.
    @discardableResult
    func add(_ edit: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = last
        let task = Task { @MainActor in
            await previous?.value
            await edit()
        }
        last = task
        return task
    }
}
