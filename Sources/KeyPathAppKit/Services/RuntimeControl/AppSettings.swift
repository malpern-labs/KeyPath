import Foundation
import KeyPathCore
import KeyPathRulesCore

/// Every app setting the command line can list and change. Each is set the way the
/// Settings window sets it, inside the running app, so the change shows at once.
@MainActor
struct AppSettings {
    struct Setting {
        let name: String
        let summary: String
        let choices: [String]
        /// The `PreferencesService` property behind it, so a new one can't be forgotten.
        var preference: String?
        let read: @MainActor () -> String
        let write: @MainActor (String) async throws -> Void
    }

    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? {
            message
        }
    }

    /// Settings that live outside `PreferencesService` and act on the Mac.
    @MainActor
    struct Services {
        var loginItem: @MainActor () async -> Bool = {
            await LaunchAtLoginController.shared.refresh()
            return LaunchAtLoginController.shared.isEnabled
        }

        var setLoginItem: @MainActor (Bool) async throws -> Void = { try await LaunchAtLoginController.shared.setEnabled($0) }
        var updates: UpdateService = .shared
        var globalShortcuts: @MainActor () -> Bool = { GlobalHotkeyService.shared.isEnabled }
        var setGlobalShortcuts: @MainActor (Bool) -> Void = { GlobalHotkeyService.shared.isEnabled = $0 }
        var shortcuts: GlobalHotkeyService = .shared
        var sound: @MainActor () -> (id: String, volume: Float) = {
            (TypingSoundsManager.shared.selectedProfile.id, TypingSoundsManager.shared.volume)
        }

        var setSound: @MainActor (SoundProfile) -> Void = { TypingSoundsManager.shared.selectedProfile = $0 }
        var setVolume: @MainActor (Float) -> Void = { TypingSoundsManager.shared.volume = $0 }
        var scripts: @MainActor () -> Bool = { ScriptSecurityService.shared.isScriptExecutionEnabled }
        var stopScripts: @MainActor () -> Void = { ScriptSecurityService.shared.isScriptExecutionEnabled = false }
        var selectKeyboardLayout: @MainActor (String) -> Void = { AutoDetectKeyboardController.shared.selectLayout($0) }
        /// Both write the key bindings too, and answer whether that worked.
        var applyLeaderTiming: @MainActor (ShortcutListGenerationInput) async -> Bool
        var applyKeymap: @MainActor (_ id: String, _ punctuation: Bool) async -> Bool
    }

    let settings: [Setting]

    func list() -> [RuntimeControl.Setting] {
        settings.map { .init(name: $0.name, value: $0.read(), choices: $0.choices, summary: $0.summary) }
    }

    /// Changes one setting and answers with what it is now.
    func set(_ name: String, to value: String) async throws -> RuntimeControl.Setting {
        guard let setting = settings.first(where: { $0.name == name.lowercased() }) else {
            throw Problem(message: "There is no setting called “\(name)”. List them with 'keypath-cli settings list'.")
        }
        try await setting.write(value.trimmingCharacters(in: .whitespacesAndNewlines))
        return .init(name: setting.name, value: setting.read(), choices: setting.choices, summary: setting.summary)
    }
}

// MARK: - The settings

extension AppSettings {
    static func forApp(_ manager: RuntimeCoordinator) async -> AppSettings {
        let services = Services(
            applyLeaderTiming: { await manager.applyShortcutListGenerationInput($0) },
            applyKeymap: { id, punctuation in
                let rules = manager.ruleCollectionsManager
                _ = await rules.setActiveKeymap(id, includePunctuation: punctuation)
                return rules.activeKeymapId == id && rules.keymapIncludesPunctuation == punctuation
            }
        )
        return await AppSettings(preferences: .shared, defaults: .standard, services: services)
    }

    init(preferences: PreferencesService, defaults: UserDefaults, services: Services) async {
        let opensAtLogin = await services.loginItem()
        settings = Self.display(preferences) + Self.lists(preferences)
            + Self.keyboard(defaults, services) + Self.leader(preferences, services)
            + Self.feedback(preferences, defaults, services) + Self.system(preferences, defaults, services, opensAtLogin: opensAtLogin)
    }

    private static func display(_ preferences: PreferencesService) -> [Setting] {
        [
            choice("on-screen-display", "What appears while a layer is active", in: preferences, \.contextHUDDisplayMode,
                   [("keyboard", .overlayOnly), ("shortcut-list", .hudOnly), ("both", .both), ("off", .none)]),
            choice("key-labels", "How special keys are labeled on the on-screen keyboard", in: preferences, \.keyLabelStyle,
                   [("automatic", .automatic), ("symbols", .symbols), ("words", .text)]),
            choice("layer-key-labels", "How keys a layer uses are labeled (prototype)", in: preferences, \.layerKeyLabelStyle,
                   [("today", .today), ("corner-letter", .cornerLetter), ("layer-icon", .layerIcon)]),
            choice("action-labels", "Labels on keys with several actions", in: preferences, \.overlayHidesActionLegends,
                   [("all", false), ("fewer", true)]),
            number("overlay-opacity", "How solid the on-screen keyboard is, in percent", 30 ... 100, preference: "overlayOpacity",
                   read: { Int((preferences.overlayOpacity * 100).rounded()) },
                   write: { preferences.overlayOpacity = Double($0) / 100 }),
            toggle("overlay-fades-when-idle", "Fade the on-screen keyboard after a while without typing", in: preferences, \.overlayFadesWhenIdle),
            Setting(name: "hide-overlay-in", summary: "Apps the on-screen keyboard stays out of: bundle identifiers with commas, or none", choices: [],
                    preference: "overlaySuppressedBundleIDs",
                    read: { words(preferences.overlaySuppressedBundleIDs) },
                    write: { preferences.overlaySuppressedBundleIDs = Set(items($0)) }),
        ]
    }

    private static func lists(_ preferences: PreferencesService) -> [Setting] {
        let topics = NeovimTerminalCategory.allCases.map(\.rawValue)
        return [
            toggle("sequence-hints", "Show the next keys when you pause during a sequence", in: preferences, \.showSequenceHints),
            choice("hint-delay", "Milliseconds before hints appear", in: preferences, \.hintDelay,
                   HintDelay.allCases.map { ("\($0.rawValue)", $0) }),
            Setting(name: "neovim-topics", summary: "Neovim topics in the quick reference, with commas", choices: topics,
                    preference: "neovimReferenceTopics",
                    read: { words(preferences.neovimReferenceTopics) },
                    write: { text in
                        let chosen = items(text)
                        guard !chosen.isEmpty, chosen.allSatisfy(topics.contains) else { throw refused("neovim-topics", text, topics) }
                        preferences.neovimReferenceTopics = Set(chosen)
                    }),
        ]
    }

    private static func keyboard(_ defaults: UserDefaults, _ services: Services) -> [Setting] {
        let keymap: @MainActor () -> String = { defaults.string(forKey: KeymapPreferences.keymapIdKey) ?? LogicalKeymap.defaultId }
        let punctuation: @MainActor () -> Bool = { KeymapPreferences.includePunctuation(for: keymap(), userDefaults: defaults) }
        let apply: @MainActor (String, Bool) async throws -> Void = { id, includes in
            guard await services.applyKeymap(id, includes) else {
                throw Problem(message: "KeyPath couldn't switch to that layout. The letter layout is \(keymap()).")
            }
            let store = defaults.string(forKey: KeymapPreferences.includePunctuationStoreKey) ?? "{}"
            defaults.set(KeymapPreferences.updatedIncludePunctuationStore(from: store, keymapId: id, includePunctuation: includes),
                         forKey: KeymapPreferences.includePunctuationStoreKey)
            defaults.set(id, forKey: KeymapPreferences.keymapIdKey)
        }
        return [
            pick("keyboard", "The keyboard shown on screen", PhysicalLayout.all.map(\.id),
                 read: { defaults.string(forKey: LayoutPreferences.layoutIdKey) ?? LayoutPreferences.defaultLayoutId },
                 write: { services.selectKeyboardLayout($0) }),
            pick("letter-layout", "Where the letters are", LogicalKeymap.all.map(\.id), read: keymap,
                 write: { try await apply($0, KeymapPreferences.includePunctuation(for: $0, userDefaults: defaults)) }),
            flag("letter-layout-punctuation", "Move punctuation with the letter layout too", read: punctuation,
                 write: { try await apply(keymap(), $0) }),
            pick("keycap-colors", "Colors of the on-screen keyboard", GMKColorway.all.map(\.id),
                 read: { defaults.string(forKey: "overlayColorwayId") ?? GMKColorway.default.id },
                 write: { defaults.set($0, forKey: "overlayColorwayId") }),
        ]
    }

    private static func leader(_ preferences: PreferencesService, _ services: Services) -> [Setting] {
        let apply: @MainActor (ShortcutListGenerationInput) async throws -> Void = {
            guard await services.applyLeaderTiming($0) else {
                throw Problem(message: "KeyPath couldn't save the Leader key timing, so nothing changed.")
            }
        }
        let keepActive: [(String, ContextHUDTriggerMode)] = [("while-held", .holdToShow), ("one-key", .tapToToggle)]
        return [
            pick("leader-keeps-navigation", "How long Navigation stays on after the Leader key", keepActive.map(\.0),
                 preference: "contextHUDTriggerMode",
                 read: { keepActive.first { $0.1 == preferences.contextHUDTriggerMode }!.0 },
                 write: { name in
                     let now = preferences.shortcutListGenerationInput
                     try await apply(.init(triggerMode: keepActive.first { $0.0 == name }!.1, holdDelayPreset: now.holdDelayPreset,
                                           customHoldDelayMs: now.customHoldDelayMs))
                 }),
            number("leader-hold-delay", "Milliseconds to hold the Leader key", PreferencesService.contextHUDHoldDelayRange,
                   preference: "contextHUDHoldDelayPreset", read: { preferences.contextHUDHoldDelayMs },
                   write: { delay in
                       let now = preferences.shortcutListGenerationInput
                       let preset = ContextHUDHoldDelayPreset.allCases.first { $0.milliseconds == delay } ?? .custom
                       try await apply(.init(triggerMode: now.triggerMode, holdDelayPreset: preset,
                                             customHoldDelayMs: preset == .custom ? delay : now.customHoldDelayMs))
                   }),
        ]
    }

    private static func feedback(_ preferences: PreferencesService, _ defaults: UserDefaults, _ services: Services) -> [Setting] {
        [
            toggle("notifications", "Notifications about remapping", in: preferences, \.notificationsEnabled),
            stored("layer-notifications", "Banner and sound when the layer changes", defaults, LayerIndicatorManager.disabledKey, inverted: true),
            toggle("password-field-badge", "Always show the badge at password fields", in: preferences, \.alwaysShowSecureInputBadge),
            stored("caps-word-cursor", "Show Caps Word next to the pointer", defaults, CapsWordCursorIndicator.preferenceKey),
            pick("typing-sounds", "Sound made as you type", SoundProfile.all.map(\.id), read: { services.sound().id },
                 write: { id in services.setSound(SoundProfile.all.first { $0.id == id }!) }),
            number("typing-volume", "Loudness of typing sounds, in percent", 0 ... 100,
                   read: { Int((services.sound().volume * 100).rounded()) }, write: { services.setVolume(Float($0) / 100) }),
            pick("learning-tips", "When tips appear", LearningTipsMode.allCases.map(\.rawValue),
                 read: { FeatureFlags.learningTipsMode.rawValue },
                 write: { FeatureFlags.setLearningTipsMode(LearningTipsMode(rawValue: $0)!) }),
            stored("vim-advanced-hints", "Show advanced Vim hints", defaults, "kindaVim.showAdvancedHints"),
            stored("vim-hints-in-terminals", "Show Vim hints in terminal apps", defaults, "kindaVim.showHintsInTerminals"),
            stored("vim-usage-stats", "Count which Vim commands you use, on this Mac", defaults, KindaVimTelemetryStore.optInKey),
        ]
    }

    private static func system(_ preferences: PreferencesService, _ defaults: UserDefaults, _ services: Services, opensAtLogin: Bool) -> [Setting] {
        let updates = services.updates
        let canUpdate: @MainActor () throws -> Void = {
            guard !updates.usesManualDownloads else {
                throw Problem(message: "This copy of KeyPath is updated by hand, so it has no update settings.")
            }
        }
        var login = opensAtLogin
        return [
            flag("open-at-login", "Open KeyPath when you log in", read: { login }, write: { enabled in
                try await services.setLoginItem(enabled)
                login = await services.loginItem()
            }),
            flag("global-shortcuts", "Shortcuts that show the on-screen keyboard from any app", read: services.globalShortcuts,
                 write: { services.setGlobalShortcuts($0) }),
            shortcut("shortcut-overlay", "Keys that show or hide the on-screen keyboard", .toggleOverlay, services.shortcuts),
            shortcut("shortcut-center", "Keys that center the on-screen keyboard at its usual size", .resetOverlay, services.shortcuts),
            shortcut("shortcut-inspector", "Keys that open or close the inspector", .toggleDrawer, services.shortcuts),
            flag("check-for-updates", "Look for updates once a day", read: { updates.automaticallyChecksForUpdates },
                 write: { try canUpdate(); updates.setAutomaticChecks(enabled: $0) }),
            flag("install-updates", "Install updates when you quit KeyPath", read: { updates.automaticallyDownloadsUpdates },
                 write: { enabled in
                     try canUpdate()
                     updates.setAutomaticDownloads(enabled: enabled)
                     guard updates.automaticallyDownloadsUpdates == enabled else {
                         throw Problem(message: "Updates can install by themselves only when check-for-updates is on.")
                     }
                 }),
            pick("update-channel", "Which updates to get", UpdateChannel.allCases.map { $0.rawValue.lowercased() },
                 read: { updates.updateChannel.rawValue.lowercased() },
                 write: { name in
                     try canUpdate()
                     updates.setUpdateChannel(UpdateChannel.allCases.first { $0.rawValue.lowercased() == name }!)
                 }),
            flag("scripts", "Let Quick Launcher run scripts", read: services.scripts, write: { enabled in
                guard !enabled || services.scripts() else {
                    throw Problem(message: "Scripts can run any command, so turn this on yourself in Settings → Advanced → Scripts & Links.")
                }
                if !enabled { services.stopScripts() }
            }),
            flag("incident-history", "Keep remapping failures and recoveries on this Mac for 30 days",
                 read: { defaults.bool(forKey: IncidentHistory.preference) }, write: { enabled in
                     defaults.set(enabled, forKey: IncidentHistory.preference)
                     IncidentHistory.record(enabled ? .enabled : nil, clearing: !enabled)
                 }),
            flag("debug-logging", "Log debug messages and the keys you press", preference: "debugLogging",
                 read: { preferences.debugLogging }, write: { enabled in
                     guard !enabled || preferences.debugLogging else {
                         throw Problem(message: "This writes the keys you press to a file, so turn it on yourself in Settings → Advanced → Logs & Diagnostics → Details….")
                     }
                     if !enabled { preferences.debugLogging = false }
                 }),
        ]
    }
}

// MARK: - Kinds of setting

private extension AppSettings {
    static func items(_ text: String) -> [String] {
        text == "none" ? [] : text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func words(_ values: Set<String>) -> String {
        values.isEmpty ? "none" : values.sorted().joined(separator: ",")
    }

    static func refused(_ name: String, _ value: String, _ choices: [String]) -> Problem {
        Problem(message: "\(name) can't be “\(value)”. It takes \(choices.joined(separator: ", ")).")
    }

    static func pick(_ name: String, _ summary: String, _ choices: [String], preference: String? = nil,
                     read: @escaping @MainActor () -> String,
                     write: @escaping @MainActor (String) async throws -> Void) -> Setting
    {
        Setting(name: name, summary: summary, choices: choices, preference: preference, read: read, write: { value in
            guard choices.contains(value) else { throw refused(name, value, choices) }
            try await write(value)
        })
    }

    static func shortcut(_ name: String, _ summary: String, _ action: GlobalHotkeyAction, _ service: GlobalHotkeyService) -> Setting {
        Setting(name: name, summary: summary + ", such as \(action.usual.text), or none", choices: [],
                read: { service.shortcuts[action]?.text ?? "none" }, write: { text in
                    if text == "none" { return service.set(nil, for: action) }
                    guard let keys = GlobalShortcut(text: text) else {
                        throw Problem(message: "“\(text)” isn't a shortcut. Write it like \(action.usual.text), with control, option, shift and command.")
                    }
                    if let problem = keys.problem { throw Problem(message: problem) }
                    if case let .keyPath(other)? = service.conflict(keys, for: action) {
                        throw Problem(message: "\(keys.text) is already the shortcut for \(other.title).")
                    }
                    service.set(keys, for: action)
                })
    }

    static func flag(_ name: String, _ summary: String, preference: String? = nil, read: @escaping @MainActor () -> Bool,
                     write: @escaping @MainActor (Bool) async throws -> Void) -> Setting
    {
        pick(name, summary, ["on", "off"], preference: preference, read: { read() ? "on" : "off" }, write: { try await write($0 == "on") })
    }

    static func number(_ name: String, _ summary: String, _ range: ClosedRange<Int>, preference: String? = nil,
                       read: @escaping @MainActor () -> Int, write: @escaping @MainActor (Int) async throws -> Void) -> Setting
    {
        let takes = "\(range.lowerBound)-\(range.upperBound)"
        return Setting(name: name, summary: summary, choices: [takes], preference: preference, read: { "\(read())" }, write: { value in
            guard let number = Int(value), range.contains(number) else { throw refused(name, value, [takes]) }
            try await write(number)
        })
    }

    static func stored(_ name: String, _ summary: String, _ defaults: UserDefaults, _ key: String, inverted: Bool = false) -> Setting {
        flag(name, summary, read: { (defaults.object(forKey: key) as? Bool ?? inverted) != inverted },
             write: { defaults.set($0 != inverted, forKey: key) })
    }

    static func toggle(_ name: String, _ summary: String, in preferences: PreferencesService,
                       _ path: ReferenceWritableKeyPath<PreferencesService, Bool>) -> Setting
    {
        choice(name, summary, in: preferences, path, [("on", true), ("off", false)])
    }

    static func choice<Value: Equatable>(_ name: String, _ summary: String, in preferences: PreferencesService,
                                         _ path: ReferenceWritableKeyPath<PreferencesService, Value>,
                                         _ values: [(String, Value)]) -> Setting
    {
        pick(name, summary, values.map(\.0), preference: "\(path)".components(separatedBy: ".").last,
             read: { values.first { $0.1 == preferences[keyPath: path] }!.0 },
             write: { chosen in preferences[keyPath: path] = values.first { $0.0 == chosen }!.1 })
    }
}
