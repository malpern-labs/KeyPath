/// Runs a page's edits one at a time, in the order they were made. Two quick choices on a
/// pack that is off would otherwise both turn it on.
@MainActor
final class PackEditQueue {
    private var last: Task<Void, Never>?

    func run(_ edit: @escaping @MainActor () async -> Void) async {
        let previous = last
        let task = Task { @MainActor in
            await previous?.value
            await edit()
        }
        last = task
        await task.value
    }
}
