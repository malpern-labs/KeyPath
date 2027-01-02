import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore
import KeyPathWizardCore
import Observation

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    typealias Handler = () -> Void

    // MARK: - Handlers

    private let bringToFrontHandler: Handler
    private let fixHandler: (WizardPage?) -> Void
    private let openSettingsHandler: Handler
    private let openSettingsRulesHandler: Handler
    private let quitHandler: Handler

    // MARK: - UI Components

    private let statusItem: NSStatusItem
    private let menu: NSMenu

    // MARK: - State Observation

    private var keymapObservationTask: Task<Void, Never>?
    private weak var appStateController: MainAppStateController?
    private weak var ruleCollectionsManager: RuleCollectionsManager?
    private weak var lifecycle: ServiceLifecycleCoordinator?

    /// Cached app keymaps, keyed by bundle identifier.
    /// Updated asynchronously; read synchronously during menu building.
    private var cachedAppKeymaps: [String: AppKeymap] = [:]

    /// Whether the status menu is currently open. Used to rebuild live when an
    /// async keymap load resolves mid-display.
    private var isMenuOpen = false

    // MARK: - Feature IDs (in display order: approachable → nerdy)

    private static let featureCollections: [(id: UUID, name: String)] = [
        (RuleCollectionIdentifier.launcher, String(localized: "Quick Launcher")),
        (RuleCollectionIdentifier.windowSnapping, String(localized: "Window Management")),
        (RuleCollectionIdentifier.vimNavigation, String(localized: "Vim Motions")),
        (RuleCollectionIdentifier.homeRowMods, String(localized: "Home Row Mods"))
    ]

    // MARK: - Initialization

    init(
        bringToFrontHandler: @escaping Handler,
        fixHandler: @escaping (WizardPage?) -> Void,
        openSettingsHandler: @escaping Handler,
        openSettingsRulesHandler: @escaping Handler,
        quitHandler: @escaping Handler
    ) {
        self.bringToFrontHandler = bringToFrontHandler
        self.fixHandler = fixHandler
        self.openSettingsHandler = openSettingsHandler
        self.openSettingsRulesHandler = openSettingsRulesHandler
        self.quitHandler = quitHandler
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu = NSMenu()

        super.init()

        configureButton()
        configureMenu()
    }

    /// Configure with dependencies for state observation
    func configure(
        appStateController: MainAppStateController,
        ruleCollectionsManager: RuleCollectionsManager,
        lifecycle: ServiceLifecycleCoordinator? = nil
    ) {
        self.appStateController = appStateController
        self.lifecycle = lifecycle
        self.ruleCollectionsManager = ruleCollectionsManager

        // Poll validation state and issues changes to update icon
        Task { @MainActor [weak self] in
            var lastState: MainAppStateController.ValidationState?
            var lastIssueCount: Int?
            var lastStopReason: [Bool]?
            while let self, !Task.isCancelled {
                let state = appStateController.validationState
                let issueCount = appStateController.issues.count
                let stopReason = [turnedOff, pausedByMacOS, lifecycle?.knownStartRefusal != nil]
                if state != lastState || issueCount != lastIssueCount || stopReason != lastStopReason {
                    lastStopReason = stopReason
                    lastState = state
                    lastIssueCount = issueCount
                    updateStatusIcon()
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }

        // Observe app keymap changes to keep cache fresh
        keymapObservationTask?.cancel()
        keymapObservationTask = Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .appKeymapsDidChange) {
                guard let self, !Task.isCancelled else { break }
                refreshAppKeymapCache()
            }
        }

        // Initial icon update
        updateStatusIcon()

        // Initial cache load
        refreshAppKeymapCache()

        AppLogger.shared.log("📊 [MenuBar] Configured with state observation")
    }

    // MARK: - Button Configuration

    private func configureButton() {
        guard let button = statusItem.button else { return }

        setButtonSymbol("keyboard")

        button.imagePosition = .imageOnly
        button.toolTip = "KeyPath"
    }

    private func setButtonSymbol(_ name: String) {
        guard let button = statusItem.button else { return }
        if let image = NSImage(systemSymbolName: name, accessibilityDescription: "KeyPath") {
            image.isTemplate = true
            button.image = image
        } else {
            button.title = "⌨︎"
        }
    }

    private func configureMenu() {
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    // MARK: - Dynamic Icon Updates

    enum Status: Equatable {
        case running, turnedOff, pausedByMacOS, needsSetup, cannotStart

        /// The person, or Secure Input, stops the session on purpose, so the health checks
        /// also report a stopped runtime. Neither is a setup problem.
        static func resolve(turnedOff: Bool, pausedByMacOS: Bool, healthy: Bool, startRefused: Bool) -> Status {
            if turnedOff { return .turnedOff }
            if pausedByMacOS { return .pausedByMacOS }
            if healthy { return .running }
            return startRefused ? .cannotStart : .needsSetup
        }
    }

    private var turnedOff: Bool {
        lifecycle?.isTurnedOff == true
    }

    private var pausedByMacOS: Bool {
        lifecycle?.secureInputPause != nil
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let status = Status.resolve(turnedOff: turnedOff, pausedByMacOS: pausedByMacOS, healthy: appStateController?.menuBarSystemHealthy != false,
                                    startRefused: lifecycle?.knownStartRefusal != nil)
        let symbol = switch status {
        case .turnedOff: "power.circle"
        case .pausedByMacOS: "pause.circle"
        case .running, .needsSetup, .cannotStart: "keyboard"
        }
        setButtonSymbol(symbol)
        button.alphaValue = [.needsSetup, .cannotStart].contains(status) ? 0.5 : 1.0
        button.toolTip = switch status {
        case .running: String(localized: "KeyPath - Running")
        case .turnedOff: String(localized: "KeyPath is Off")
        case .pausedByMacOS: String(localized: "KeyPath - Paused by macOS")
        case .needsSetup: String(localized: "KeyPath - Needs Setup")
        case .cannotStart: String(localized: "KeyPath - Remapping Can’t Start")
        }
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_: NSMenu) {
        rebuildMenu()
    }

    func menuWillOpen(_: NSMenu) {
        isMenuOpen = true
        // Reload app keymaps each time the menu opens so the per-app section is
        // current. If the (async) load resolves while the menu is still open,
        // refreshAppKeymapCache rebuilds it live — fixing the first-open race
        // where the cache hadn't populated yet.
        refreshAppKeymapCache()
    }

    func menuDidClose(_: NSMenu) {
        isMenuOpen = false
    }

    // MARK: - Menu Building

    private func rebuildMenu() {
        menu.removeAllItems()

        let isHealthy = appStateController?.menuBarSystemHealthy ?? true
        let issues = appStateController?.issues ?? []

        let status = Status.resolve(turnedOff: turnedOff, pausedByMacOS: pausedByMacOS, healthy: isHealthy && issues.isEmpty,
                                    startRefused: lifecycle?.knownStartRefusal != nil)
        switch status {
        case .running, .turnedOff, .pausedByMacOS: buildHealthyMenu(status)
        case .needsSetup, .cannotStart: buildUnhealthyMenu(status, issues: issues)
        }
    }

    private func buildHealthyMenu(_ status: Status) {
        let title = switch status {
        case .turnedOff: String(localized: "KeyPath is Off")
        case .pausedByMacOS: String(localized: "Paused by macOS")
        case .running, .needsSetup, .cannotStart: String(localized: "KeyPath Running")
        }
        // Status header
        let statusMenuItem = NSMenuItem(
            title: title,
            action: #selector(handleStatusClick),
            keyEquivalent: ""
        )
        statusMenuItem.target = self
        statusMenuItem.image = createStatusDot(color: status == .running ? .systemGreen : .systemGray)
        menu.addItem(statusMenuItem)
        if status == .turnedOff {
            let turnOn = NSMenuItem(title: String(localized: "Turn On KeyPath"), action: #selector(handleTurnOn), keyEquivalent: "")
            turnOn.target = self
            turnOn.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
            turnOn.setAccessibilityIdentifier("menubar-turn-on")
            menu.addItem(turnOn)
        } else if status == .pausedByMacOS {
            let reason = NSMenuItem(title: String(localized: "macOS is protecting what you type"), action: nil, keyEquivalent: "")
            reason.isEnabled = false
            reason.indentationLevel = 1
            menu.addItem(reason)
        }

        // Show Keyboard Overlay (with keyboard icon and shortcut)
        let overlayItem = NSMenuItem(
            title: String(localized: "Show Keyboard Overlay"),
            action: #selector(handleShowOverlay),
            keyEquivalent: "k"
        )
        overlayItem.keyEquivalentModifierMask = [.command]
        overlayItem.target = self
        overlayItem.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        menu.addItem(overlayItem)
        menu.addItem(layerDisplayMenuItem())

        menu.addItem(.separator())

        // Feature items (with checkmarks for enabled state)
        for (id, name) in Self.featureCollections {
            let isEnabled = ruleCollectionsManager?.ruleCollections.first { $0.id == id }?.isEnabled ?? false

            let featureItem = NSMenuItem(
                title: name,
                action: #selector(handleFeatureClick),
                keyEquivalent: ""
            )
            featureItem.target = self
            featureItem.state = isEnabled ? .on : .off
            featureItem.representedObject = id
            menu.addItem(featureItem)
        }

        // App-specific mappings for frontmost app
        addAppSpecificSection()

        addFooterItems()
    }

    /// The same choices as the On Screen settings tab.
    private func layerDisplayMenuItem() -> NSMenuItem {
        let title = String(localized: "On-Screen Hints")
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "square.3.layers.3d", accessibilityDescription: nil)
        let submenu = NSMenu(title: title)
        let preferences = PreferencesService.shared
        submenu.addItem(.sectionHeader(title: String(localized: "When a layer is active")))
        for mode in ContextHUDDisplayMode.allCases {
            let choice = NSMenuItem(title: mode.displayName, action: #selector(handleLayerDisplayChoice), keyEquivalent: "")
            choice.target = self
            choice.state = mode == preferences.contextHUDDisplayMode ? .on : .off
            choice.representedObject = mode.rawValue
            choice.setAccessibilityIdentifier("menubar-layer-display-\(mode.rawValue)")
            submenu.addItem(choice)
        }
        submenu.addItem(.separator())
        let sequences = NSMenuItem(
            title: String(localized: "Show next keys when I pause"),
            action: #selector(toggleSequenceHints), keyEquivalent: ""
        )
        sequences.target = self
        sequences.state = preferences.showSequenceHints ? .on : .off
        sequences.setAccessibilityIdentifier("menubar-sequence-hints")
        submenu.addItem(sequences)
        item.submenu = submenu
        item.setAccessibilityIdentifier("menubar-layer-display")
        return item
    }

    @objc private func toggleSequenceHints() {
        PreferencesService.shared.showSequenceHints.toggle()
    }

    @objc private func handleLayerDisplayChoice(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = ContextHUDDisplayMode(rawValue: raw)
        else { return }
        PreferencesService.shared.contextHUDDisplayMode = mode
    }

    private func buildUnhealthyMenu(_ status: Status, issues: [WizardIssue]) {
        // Status header (warning state)
        let statusMenuItem = NSMenuItem(
            title: status == .cannotStart ? String(localized: "Remapping Can’t Start") : String(localized: "KeyPath Needs Setup"),
            action: nil,
            keyEquivalent: ""
        )
        statusMenuItem.isEnabled = false
        statusMenuItem.image = createStatusDot(color: .systemOrange)
        menu.addItem(statusMenuItem)

        menu.addItem(.separator())

        // Fix it CTA
        let fixItem = NSMenuItem(
            title: status == .cannotStart ? String(localized: "See Why…") : String(localized: "Fix it"),
            action: #selector(handleFixIt),
            keyEquivalent: ""
        )
        fixItem.target = self
        fixItem.image = NSImage(systemSymbolName: status == .cannotStart ? "questionmark.circle" : "wand.and.stars", accessibilityDescription: nil)
        // Map issue to appropriate wizard page for navigation
        if let firstIssue = issues.first {
            fixItem.representedObject = wizardPage(for: firstIssue)
        }
        menu.addItem(fixItem)

        // Problem message (dimmed, indented under Fix it)
        if let firstIssue = issues.first {
            let messageItem = NSMenuItem(
                title: firstIssue.title,
                action: nil,
                keyEquivalent: ""
            )
            messageItem.isEnabled = false
            messageItem.indentationLevel = 1
            menu.addItem(messageItem)
        }

        addFooterItems()
    }

    // MARK: - Helper Methods

    /// Adds Settings and Quit items to the menu (shared by healthy and unhealthy menus)
    private func addFooterItems() {
        menu.addItem(.separator())

        // Settings
        let settingsItem = NSMenuItem(
            title: String(localized: "Settings..."),
            action: #selector(handleSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settingsItem)

        // Quit
        let quitItem = NSMenuItem(
            title: String(localized: "Quit KeyPath"),
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func createStatusDot(color: NSColor) -> NSImage {
        let size = NSSize(width: 8, height: 8)
        return NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }

    /// Adds app-specific mappings section for the frontmost app
    private func addAppSpecificSection() {
        // Get frontmost app (excluding KeyPath itself)
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleId = frontApp.bundleIdentifier,
              bundleId != Bundle.main.bundleIdentifier,
              let appName = frontApp.localizedName
        else {
            return
        }

        // Get app icon (scaled to menu size)
        let appIcon: NSImage
        if let icon = frontApp.icon {
            appIcon = icon
            appIcon.size = NSSize(width: 16, height: 16)
        } else {
            appIcon = NSImage(systemSymbolName: "app.fill", accessibilityDescription: appName)
                ?? NSImage()
        }

        menu.addItem(.separator())

        // Read from the locally cached keymaps (updated asynchronously)
        let keymap = cachedAppKeymaps[bundleId]

        if let keymap, !keymap.overrides.isEmpty {
            // Header for app-specific mappings
            let headerItem = NSMenuItem(
                title: String(localized: "\(appName) Mappings"),
                action: nil,
                keyEquivalent: ""
            )
            headerItem.isEnabled = false
            headerItem.image = appIcon
            menu.addItem(headerItem)

            // Show up to 5 mappings
            for override in keymap.overrides.prefix(5) {
                let mappingItem = NSMenuItem(
                    title: "  \(override.inputKey) → \(KeyDisplayFormatter.format(override.action.displayName))",
                    action: #selector(handleAppMappingClick),
                    keyEquivalent: ""
                )
                mappingItem.target = self
                mappingItem.indentationLevel = 1
                mappingItem.representedObject = bundleId
                menu.addItem(mappingItem)
            }

            // Remaining mappings live in an "X more…" submenu so they're
            // actually viewable in the menu bar, rather than a flat row that
            // silently opens the mapper.
            if keymap.overrides.count > 5 {
                let remaining = Array(keymap.overrides.dropFirst(5))
                let moreItem = NSMenuItem(
                    title: String(localized: "  \(remaining.count) more\u{2026}"),
                    action: nil,
                    keyEquivalent: ""
                )
                moreItem.indentationLevel = 1

                let submenu = NSMenu()
                for override in remaining {
                    let item = NSMenuItem(
                        title: "\(override.inputKey) → \(KeyDisplayFormatter.format(override.action.displayName))",
                        action: #selector(handleAppMappingClick),
                        keyEquivalent: ""
                    )
                    item.target = self
                    item.representedObject = bundleId
                    submenu.addItem(item)
                }
                moreItem.submenu = submenu
                menu.addItem(moreItem)
            }
        }

        // "Add [App] rule..." action
        let createItem = NSMenuItem(
            title: String(localized: "Add \(appName) rule..."),
            action: #selector(handleCreateAppMapping),
            keyEquivalent: ""
        )
        createItem.target = self
        createItem.image = appIcon
        createItem.representedObject = (bundleId, appName, frontApp.icon)
        menu.addItem(createItem)
    }

    /// Asynchronously refresh the cached app keymaps from the store.
    /// Called on initial configure and whenever `.appKeymapsDidChange` fires.
    private func refreshAppKeymapCache() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let keymaps = await AppKeymapStore.shared.loadKeymaps()
            var keymapsByBundle: [String: AppKeymap] = [:]
            for keymap in keymaps {
                keymapsByBundle[keymap.mapping.bundleIdentifier] = keymap
            }
            cachedAppKeymaps = keymapsByBundle
            // If the menu is showing when the load lands, rebuild so the
            // per-app section appears now instead of on the next open.
            if isMenuOpen {
                rebuildMenu()
            }
        }
    }

    // MARK: - Actions

    @objc
    private func handleStatusClick() {
        bringToFrontHandler()
    }

    @objc
    private func handleTurnOn() {
        Task { await lifecycle?.startKanata(reason: "Menu bar turn on") }
    }

    @objc
    private func handleShowOverlay() {
        LiveKeyboardOverlayController.shared.toggle()
    }

    @objc
    private func handleFeatureClick(_: NSMenuItem) {
        // Open Settings > Rules tab
        openSettingsRulesHandler()
    }

    @objc
    private func handleFixIt(_ sender: NSMenuItem) {
        let targetPage = sender.representedObject as? WizardPage
        fixHandler(targetPage)
    }

    @objc
    private func handleSettings() {
        openSettingsHandler()
    }

    @objc
    private func handleQuit() {
        quitHandler()
    }

    @objc
    private func handleAppMappingClick(_ sender: NSMenuItem) {
        // Open the overlay with the mapper drawer to show/edit app mappings
        guard let bundleId = sender.representedObject as? String else { return }

        // Get app name for the notification
        let appName = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleName"] as? String }
            ?? bundleId

        // Open overlay and set the app condition
        LiveKeyboardOverlayController.shared.showForQuickLaunch()

        // Post notification to set app condition in mapper (use existing notification)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NotificationCenter.default.post(
                name: .mapperSetAppCondition,
                object: nil,
                userInfo: [
                    "bundleId": bundleId,
                    "displayName": appName
                ]
            )
        }
    }

    @objc
    private func handleCreateAppMapping(_ sender: NSMenuItem) {
        // Open the overlay with mapper drawer pre-configured for the app
        guard let info = sender.representedObject as? (String, String, NSImage?) else { return }
        let (bundleId, appName, _) = info

        // Open overlay
        LiveKeyboardOverlayController.shared.showForQuickLaunch()

        // Post notification to open mapper with app condition pre-set (use existing notification)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NotificationCenter.default.post(
                name: .mapperSetAppCondition,
                object: nil,
                userInfo: [
                    "bundleId": bundleId,
                    "displayName": appName
                ]
            )
        }
    }

    // MARK: - Issue Category Mapping

    /// Maps an issue to the appropriate wizard page for navigation
    private func wizardPage(for issue: WizardIssue) -> WizardPage {
        switch issue.category {
        case .permissions:
            // Accessibility is the only permission page.
            .accessibility
        case .daemon:
            .service
        case .installation:
            .summary
        case .systemRequirements:
            .summary
        }
    }
}
