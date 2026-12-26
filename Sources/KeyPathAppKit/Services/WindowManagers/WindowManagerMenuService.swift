import AppKit
import KeyPathCore
import KeyPathRulesCore
import Observation

/// Keeps the Leader Key menu in step with the window manager that is running.
/// It reads nothing until the person turns the rule on, and changes the live
/// config only when the menu itself changes.
@Observable
@MainActor
final class WindowManagerMenuService {
    static let shared = WindowManagerMenuService()

    enum Status: Equatable {
        case off
        case notRunning
        case showing(WindowManagerMenu)
        case unreadable(appName: String, reason: String)
    }

    struct RunningApp: Equatable {
        var bundleID: String
        var launched: Date?
        var version: String?
    }

    private(set) var status = Status.off
    /// What the live config has now.
    private(set) var menu: WindowManagerMenu?

    @ObservationIgnored private let access: WindowManagerAccess
    @ObservationIgnored private let runningApps: @MainActor () -> [RunningApp]
    @ObservationIgnored private let pause: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private let watch: (_ path: String?, _ changed: @escaping @MainActor () -> Void) -> Void
    @ObservationIgnored private var isEnabled: @MainActor () async -> Bool = { false }
    @ObservationIgnored private var apply: @MainActor (WindowManagerMenu?) async -> Bool = { _ in false }

    /// A new AeroSpace needs a moment before its command line tool answers.
    private static let launchPauses: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]
    @ObservationIgnored private var lastSeen: [RunningApp] = []
    @ObservationIgnored private var watchedPath: String?
    @ObservationIgnored private var observers: [Any] = []
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?

    init(
        access: WindowManagerAccess = .live,
        runningApps: @escaping @MainActor () -> [RunningApp] = WindowManagerMenuService.supportedAppsRunning,
        pause: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        watch: ((String?, @escaping @MainActor () -> Void) -> Void)? = nil
    ) {
        self.access = access
        self.runningApps = runningApps
        self.pause = pause
        if let watch {
            self.watch = watch
        } else {
            let watcher = ConfigFileWatcher()
            self.watch = { path, changed in
                watcher.stopWatching()
                if let path { watcher.startWatching(path: path) { changed() } }
            }
        }
    }

    // MARK: Start

    func connect(isEnabled: @escaping @MainActor () async -> Bool, apply: @escaping @MainActor (WindowManagerMenu?) async -> Bool) {
        self.isEnabled = isEnabled
        self.apply = apply
    }

    func start(manager: RuleCollectionsManager) async {
        let store = manager.ruleCollectionStore
        connect(
            isEnabled: { await store.loadCollections().contains { $0.id == RuleCollectionIdentifier.windowManagerMenu && $0.isEnabled } },
            apply: { [weak manager] in await manager?.applyWindowManagerMenu($0) ?? false }
        )
        // These apps have no Dock icon, and macOS posts no launch notification for such apps.
        observers.append(NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.runningAppsChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .ruleCollectionsChanged, object: nil, queue: NotificationObserverManager.mainOperationQueue
        ) { [weak self] _ in
            Task { @MainActor in await self?.rulesChanged() }
        })
        lastSeen = runningApps()
        await readAtStart()
    }

    /// Usually done in time for the first config to carry the menu, which saves a reload.
    /// The person's own rules never wait longer than this for another app.
    func readAtStart() async {
        startRefresh(retryingAfter: Self.launchPauses)
        let (reading, pause) = (refreshTask, pause)
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Void, Never>? = continuation
            func proceed() {
                waiting?.resume()
                waiting = nil
            }
            let limit = Task {
                try? await pause(.milliseconds(300))
                proceed()
            }
            Task {
                await reading?.value
                proceed()
                limit.cancel()
            }
        }
    }

    // MARK: Events

    /// macOS calls this for every app that opens or quits.
    func runningAppsChanged() {
        let apps = runningApps()
        guard apps != lastSeen else { return }
        lastSeen = apps
        startRefresh(retryingAfter: Self.launchPauses)
    }

    func rulesChanged() async {
        guard await isEnabled() != (status != .off) else { return }
        startRefresh()
    }

    /// Saving the file doesn't always make the app load it, so look again a few times.
    private func settingsFileChanged() {
        startRefresh(retryingAfter: [.seconds(2), .seconds(10), .seconds(30)], untilChanged: true)
    }

    func refresh() async {
        startRefresh()
        await refreshTask?.value
    }

    private func startRefresh(retryingAfter pauses: [Duration] = [], untilChanged: Bool = false) {
        let previous = refreshTask
        previous?.cancel()
        refreshTask = Task {
            // One at a time: an older read must not finish after a newer one.
            await previous?.value
            await read(retryingAfter: pauses, untilChanged: untilChanged)
        }
    }

    // MARK: Read

    private func read(retryingAfter pauses: [Duration], untilChanged: Bool) async {
        guard await isEnabled() else { return await show(.off) }
        let newest = runningApps().max { ($0.launched ?? .distantPast) < ($1.launched ?? .distantPast) }
        guard let newest, let reader = WindowManagerReader.all.first(where: { $0.bundleID == newest.bundleID }) else {
            return await show(.notRunning)
        }
        var failure = ""
        for pause in [nil] + pauses.map(Optional.some) {
            if let pause {
                // Never leave a menu for an app that has quit while waiting for the next one.
                if let menu, !runningApps().contains(where: { $0.bundleID == menu.bundleID }) { await setMenu(nil) }
                do { try await self.pause(pause) } catch { return }
            }
            guard !Task.isCancelled else { return }
            do {
                let path = try await reader.settingsPath(access)
                follow(path)
                let reading = try await reader.read(path, newest.version, access)
                guard !Task.isCancelled else { return }
                let found = WindowManagerMenu(
                    appName: reader.name, bundleID: reader.bundleID, shortcuts: reading.shortcuts, note: reading.note
                )
                failure = ""
                if untilChanged, status == .showing(found) { continue }
                return await show(.showing(found))
            } catch {
                failure = error.localizedDescription
            }
        }
        guard !Task.isCancelled, !failure.isEmpty else { return }
        await show(.unreadable(appName: reader.name, reason: failure))
    }

    private func follow(_ path: String?) {
        guard path != watchedPath else { return }
        watchedPath = path
        watch(path) { [weak self] in self?.settingsFileChanged() }
    }

    private func show(_ next: Status) async {
        status = next
        switch next {
        case let .showing(menu): await setMenu(menu)
        case .unreadable: await setMenu(nil)
        case .off, .notRunning:
            follow(nil)
            await setMenu(nil)
        }
    }

    private func setMenu(_ next: WindowManagerMenu?) async {
        guard next != menu else { return }
        // Once started, a save finishes: a newer event only cancels the waiting and reading.
        let applied = await Task { await apply(next) }.value
        if applied { menu = next }
    }

    static func supportedAppsRunning() -> [RunningApp] {
        let supported = Set(WindowManagerReader.all.map(\.bundleID))
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard let id = app.bundleIdentifier, supported.contains(id), !app.isTerminated else { return nil }
            let version = app.bundleURL.flatMap(Bundle.init(url:))?.infoDictionary?["CFBundleShortVersionString"] as? String
            return RunningApp(bundleID: id, launched: app.launchDate, version: version)
        }
    }
}
