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
        /// The live config still has the menu it had before.
        case unsaved(appName: String)
    }

    struct RunningApp: Equatable {
        var bundleID: String
        var launched: Date?
        var version: String?
    }

    private(set) var status = Status.off
    /// What the live config has now.
    private(set) var menu: WindowManagerMenu?
    /// Shortcuts in the menu that something else on this Mac also answers to.
    private(set) var clashes: [ShortcutClash] = []
    /// Shortcuts the person took out of the menu.
    private(set) var leftOut: [WindowManagerShortcut] = []

    /// What a menu shortcut can clash with.
    struct OtherShortcuts {
        var macOS: [OwnedShortcut] = []
        var rules = ShortcutClashFinder.RuleOutputs()
    }

    @ObservationIgnored private let access: WindowManagerAccess
    @ObservationIgnored private let runningApps: @MainActor () -> [RunningApp]
    @ObservationIgnored private let pause: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private let watch: (_ path: String?, _ changed: @escaping @MainActor () -> Void) -> Void
    @ObservationIgnored private var isEnabled: @MainActor () async -> Bool = { false }
    @ObservationIgnored private var apply: @MainActor (WindowManagerMenu?) async -> Bool = { _ in false }
    @ObservationIgnored private var otherShortcuts: @MainActor () -> OtherShortcuts = { OtherShortcuts() }
    @ObservationIgnored private var turnOff: @MainActor (ShortcutClash.Rule) async -> Void = { _ in }
    @ObservationIgnored private let choices: UserDefaults
    @ObservationIgnored private let press: @MainActor (WindowManagerShortcut) -> Void
    /// Everything the running app has, before the person's choices.
    @ObservationIgnored private var found: (bundleID: String, shortcuts: [WindowManagerShortcut])?
    private static let leftOutKey = "KeyPath.WindowManagers.LeftOutOfMenu"
    private static let triedKey = "KeyPath.WindowManagers.TriedAndFine"

    /// A new AeroSpace needs a moment before its command line tool answers.
    private static let launchPauses: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]
    /// While a running app can't be read, or its menu can't be saved, look again this often.
    static let retryPause = Duration.seconds(15)
    /// Reading again is harmless, but each failed save may reload the engine.
    private static let maxFailedSaves = 3
    @ObservationIgnored private var failedSaves = 0
    @ObservationIgnored private var isSample = false
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var readsInProgress = 0
    @ObservationIgnored private var currentLayer = ""
    @ObservationIgnored private var lastSeen: [RunningApp] = []
    @ObservationIgnored private var watchedPath: String?
    @ObservationIgnored private var observers: [Any] = []
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?

    init(
        access: WindowManagerAccess = .live,
        runningApps: @escaping @MainActor () -> [RunningApp] = WindowManagerMenuService.supportedAppsRunning,
        pause: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        watch: ((String?, @escaping @MainActor () -> Void) -> Void)? = nil,
        choices: UserDefaults = .standard,
        press: @escaping @MainActor (WindowManagerShortcut) -> Void = WindowManagerMenuService.pressForReal
    ) {
        self.access = access
        self.choices = choices
        self.press = press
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

    func connect(
        isEnabled: @escaping @MainActor () async -> Bool, apply: @escaping @MainActor (WindowManagerMenu?) async -> Bool,
        otherShortcuts: @escaping @MainActor () -> OtherShortcuts = { OtherShortcuts() },
        turnOff: @escaping @MainActor (ShortcutClash.Rule) async -> Void = { _ in }
    ) {
        self.isEnabled = isEnabled
        self.apply = apply
        self.otherShortcuts = otherShortcuts
        self.turnOff = turnOff
    }

    func start(manager: RuleCollectionsManager) async {
        let store = manager.ruleCollectionStore
        connect(
            isEnabled: {
                await SavedRules.load(collections: store).enabledCollections
                    .contains { $0.id == RuleCollectionIdentifier.windowManagerMenu }
            },
            apply: { [weak manager] in await manager?.applyWindowManagerMenu($0) ?? false },
            otherShortcuts: { [weak manager] in
                let hotkeys = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString)
                return OtherShortcuts(
                    macOS: ShortcutClashFinder.macOSShortcuts(hotkeys as? [String: Any] ?? [:]),
                    rules: ShortcutClashFinder.ruleOutputs(
                        collections: manager?.ruleCollections ?? [], customRules: manager?.customRules ?? []
                    )
                )
            },
            turnOff: { [weak manager] rule in
                switch rule {
                case let .collection(id): _ = await manager?.toggleCollection(id: id, isEnabled: false)
                case let .custom(id): await manager?.toggleCustomRule(id: id, isEnabled: false)
                }
            }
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
        observers.append(NotificationCenter.default.addObserver(for: KanataLayerChange.self) { [weak self] change in
            self?.layerChanged(change.layerName)
        })
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: .init("AppleSelectedInputSourcesChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.keyboardLanguageChanged() }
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
        findClashes()
        guard await isEnabled() != (status != .off) || failedSaves >= Self.maxFailedSaves else { return }
        startRefresh()
    }

    /// AeroSpace can load new settings long after its file was saved, and says nothing.
    /// Look when the menu closes: a reload while its keys are held could type into a document.
    func layerChanged(_ name: String) {
        let closed = currentLayer == WindowManagerMenu.layer && name.lowercased() != WindowManagerMenu.layer
        currentLayer = name.lowercased()
        // A read in progress may still be waiting to look again, so don't replace it.
        if closed, readsInProgress == 0 { startRefresh() }
    }

    func keyboardLanguageChanged() {
        guard WindowManagerReader.all.contains(where: { reader in
            reader.followsKeyboardLanguage && lastSeen.contains { $0.bundleID == reader.bundleID }
        }) else { return }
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

    /// The page as it looks with these clashes, for previews and picture tests. It reads and saves nothing.
    static func sample(_ menu: WindowManagerMenu, clashes: [ShortcutClash], leftOut: [WindowManagerShortcut]) -> WindowManagerMenuService {
        let sample = WindowManagerMenuService(runningApps: { [] }, watch: { _, _ in }, choices: UserDefaults(), press: { _ in })
        sample.isSample = true
        (sample.status, sample.menu, sample.clashes, sample.leftOut) = (.showing(menu), menu, clashes, leftOut)
        return sample
    }

    private func startRefresh(retryingAfter pauses: [Duration] = [], untilChanged: Bool = false) {
        guard !isSample else { return }
        let previous = refreshTask
        previous?.cancel()
        retryTask?.cancel()
        readsInProgress += 1
        refreshTask = Task {
            defer { readsInProgress -= 1 }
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
                self.found = (reader.bundleID, reading.shortcuts)
                let out = chosen(Self.leftOutKey, for: reader.bundleID)
                let found = WindowManagerMenu(
                    appName: reader.name, bundleID: reader.bundleID,
                    shortcuts: reading.shortcuts.filter { $0.chordID.map(out.contains) != true }, note: reading.note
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
        var wanted: WindowManagerMenu?
        var canRead = true
        switch next {
        case let .showing(menu): wanted = menu
        case .unreadable, .unsaved: canRead = false
        case .off, .notRunning: follow(nil)
        }
        let appName = (wanted ?? menu)?.appName
        if await !setMenu(wanted), let appName {
            status = .unsaved(appName: appName)
        }
        findClashes()
        if !canRead || (failedSaves > 0 && failedSaves < Self.maxFailedSaves) { retryLater() }
    }

    // MARK: Clashes

    /// Cheap enough to run whenever a rule or the menu changes: it reads one preference and the rules in memory.
    private func findClashes() {
        guard case let .showing(menu) = status, let found, found.bundleID == menu.bundleID else {
            (clashes, leftOut) = ([], [])
            return
        }
        let out = chosen(Self.leftOutKey, for: menu.bundleID)
        let tried = chosen(Self.triedKey, for: menu.bundleID)
        leftOut = found.shortcuts.filter { $0.chordID.map(out.contains) == true }
        let others = otherShortcuts()
        clashes = ShortcutClashFinder.clashes(
            for: menu.rows.map(\.shortcut), macOS: others.macOS, sentByRules: others.rules.sent, hasHyperKey: others.rules.hasHyperKey
        ).filter { $0.isKnown || $0.shortcut.chordID.map(tried.contains) != true }
    }

    /// The menu stops offering this shortcut. The window manager keeps it.
    func leaveOut(_ shortcut: WindowManagerShortcut) async {
        choose(Self.leftOutKey, shortcut, true)
        await refresh()
    }

    func putBack(_ shortcut: WindowManagerShortcut) async {
        choose(Self.leftOutKey, shortcut, false)
        await refresh()
    }

    func turnOffRule(_ rule: ShortcutClash.Rule) async {
        await turnOff(rule)
        findClashes()
    }

    /// Presses the shortcut as the menu would, for the person to watch what answers.
    func tryOut(_ shortcut: WindowManagerShortcut) {
        press(shortcut)
    }

    /// The person tried it and only the window manager answered.
    func nothingElseHappened(_ shortcut: WindowManagerShortcut) {
        choose(Self.triedKey, shortcut, true)
        findClashes()
    }

    private func chosen(_ key: String, for bundleID: String) -> Set<String> {
        Set((choices.dictionary(forKey: key)?[bundleID] as? [String]) ?? [])
    }

    private func choose(_ key: String, _ shortcut: WindowManagerShortcut, _ isChosen: Bool) {
        guard let bundleID = found?.bundleID, let id = shortcut.chordID else { return }
        var all = choices.dictionary(forKey: key) ?? [:]
        var mine = chosen(key, for: bundleID)
        if isChosen { mine.insert(id) } else { mine.remove(id) }
        all[bundleID] = mine.sorted()
        choices.set(all, forKey: key)
    }

    static func pressForReal(_ shortcut: WindowManagerShortcut) {
        guard let key = shortcut.key, let code = KanataKeyCodeMap.keyCode(for: KanataKeyConverter.convertToKanataKey(key)),
              let source = CGEventSource(stateID: .hidSystemState)
        else { return }
        var flags: CGEventFlags = []
        if shortcut.modifiers.contains(.control) { flags.insert(.maskControl) }
        if shortcut.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if shortcut.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if shortcut.modifiers.contains(.command) { flags.insert(.maskCommand) }
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    private func retryLater() {
        // This runs inside the read it follows; a newer one already waiting replaces both.
        guard !Task.isCancelled else { return }
        retryTask = Task { [weak self, pause] in
            do { try await pause(Self.retryPause) } catch { return }
            guard !Task.isCancelled else { return }
            self?.startRefresh()
        }
    }

    @discardableResult
    private func setMenu(_ next: WindowManagerMenu?) async -> Bool {
        guard next != menu || failedSaves > 0 else { return true }
        // Once started, a save finishes: a newer event only cancels the waiting and reading.
        let applied = await Task { await apply(next) }.value
        failedSaves = applied ? 0 : failedSaves + 1
        if applied { menu = next }
        return applied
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
