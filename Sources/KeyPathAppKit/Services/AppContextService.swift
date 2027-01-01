import AppKit
import Foundation
import KeyPathCore
import KeyPathRulesCore
import Observation

/// Service that monitors frontmost application changes and signals Kanata
/// to activate/deactivate app-specific virtual keys.
///
/// See ADR-027 for the full architecture.
///
/// ## Usage
/// ```swift
/// let service = AppContextService.shared
/// await service.start(tcpClient: kanataTCPClient)
/// ```
///
/// ## Flow
/// 1. NSWorkspace notifies of app activation
/// 2. Service looks up bundle ID in AppKeymapStore
/// 3. If mapping exists, sends ActOnFakeKey to Kanata:
///    - Release previous VK (if any)
///    - Press new VK
@MainActor
@Observable
public final class AppContextService {
    // MARK: - Singleton

    public static let shared = AppContextService()

    // MARK: - Observable State

    /// The currently active app's bundle identifier (nil if no app has focus)
    public private(set) var currentBundleIdentifier: String?

    /// The currently active virtual key (nil if current app has no keymap)
    public private(set) var currentVirtualKey: String?

    /// Whether the service is actively monitoring
    public private(set) var isMonitoring: Bool = false

    // MARK: - Dependencies

    @ObservationIgnored private let preferences: PreferencesService
    @ObservationIgnored private let appKeymapStore: AppKeymapStore
    @ObservationIgnored private let actionSender: ((String, KanataTCPClient.FakeKeyAction) async -> Bool)?

    // MARK: - Private State

    @ObservationIgnored private var tcpClient: KanataTCPClient?
    @ObservationIgnored private let workspaceObservers = NotificationObserverManager()

    /// Cache of bundle ID → virtual key name mappings
    @ObservationIgnored private var bundleToVKMapping: [String: String] = [:]
    @ObservationIgnored private var isApplyingVirtualKey = false
    /// Every key the engine may be holding, also when a press failed or met a reload.
    /// Releasing one that it isn't holding does nothing.
    @ObservationIgnored private var possiblyHeld: Set<String> = []
    @ObservationIgnored private var engineReloads = 0
    /// Changes when monitoring starts or stops, so that work from before it ends.
    @ObservationIgnored private var session = 0

    // MARK: - Initialization

    init(
        preferences: PreferencesService = .shared,
        appKeymapStore: AppKeymapStore = .shared,
        actionSender: ((String, KanataTCPClient.FakeKeyAction) async -> Bool)? = nil
    ) {
        self.preferences = preferences
        self.appKeymapStore = appKeymapStore
        self.actionSender = actionSender
    }

    // MARK: - Lifecycle

    /// Start monitoring app changes and signaling the engine over the
    /// worker's control socket.
    public func start() async {
        guard !isMonitoring else {
            AppLogger.shared.log("⚠️ [AppContextService] Already monitoring, ignoring start()")
            return
        }

        AppLogger.shared.log("🚀 [AppContextService] Starting app context monitoring")

        beginSession()
        tcpClient = KanataTCPClient()

        // Load mappings from store
        await reloadMappings()

        // Set up workspace notification observer
        setupWorkspaceObserver()

        // Process current frontmost app immediately
        if let frontApp = NSWorkspace.shared.frontmostApplication {
            await handleAppActivation(bundleIdentifier: frontApp.bundleIdentifier)
        }

        isMonitoring = true
        AppLogger.shared.log("✅ [AppContextService] Now monitoring \(bundleToVKMapping.count) app mappings")
    }

    /// Stop monitoring app changes.
    ///
    /// This method is async to ensure the current virtual key is properly released
    /// before returning.
    public func stop() async {
        guard isMonitoring else { return }

        AppLogger.shared.log("🛑 [AppContextService] Stopping app context monitoring")

        // Remove workspace observers
        workspaceObservers.removeAll()

        // Release any virtual key (await to ensure it completes)
        let held = possiblyHeld.sorted()
        beginSession()
        for key in held {
            _ = await sendFakeKeyAction(name: key, action: .release)
        }

        isMonitoring = false
        currentBundleIdentifier = nil
        await tcpClient?.cancelInflightAndCloseConnection()
        tcpClient = nil

        AppLogger.shared.log("✅ [AppContextService] Stopped")
    }

    /// The engine replaces its layout when it reloads, and lets go of every virtual key. Press
    /// the current app's key again. Anything in `possiblyHeld` stays there, because a press may
    /// have reached the new layout before this call.
    func engineDidReload() async {
        currentVirtualKey = nil
        engineReloads += 1
        if let bundleId = currentBundleIdentifier {
            await handleAppActivation(bundleIdentifier: bundleId)
        }
    }

    /// Reload mappings from the store.
    /// Call this after modifying app keymaps to pick up changes.
    public func reloadMappings() async {
        bundleToVKMapping = await appKeymapStore.getBundleToVKMapping()
        AppLogger.shared.log("🔄 [AppContextService] Reloaded \(bundleToVKMapping.count) app mappings")

        // Re-evaluate current app
        if let bundleId = currentBundleIdentifier {
            await handleAppActivation(bundleIdentifier: bundleId)
        }
    }

    // MARK: - Private Methods

    private func beginSession() {
        session += 1
        isApplyingVirtualKey = false
        currentVirtualKey = nil
        possiblyHeld = []
    }

    private func setupWorkspaceObserver() {
        workspaceObservers.observe(
            NSWorkspace.didActivateApplicationNotification,
            center: NSWorkspace.shared.notificationCenter
        ) { [weak self] notification in
            guard let self, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }

            Task { @MainActor in
                await self.handleAppActivation(bundleIdentifier: app.bundleIdentifier)
            }
        }

        AppLogger.shared.log("👁️ [AppContextService] Workspace observer installed")
    }

    private func handleAppActivation(bundleIdentifier: String?) async {
        currentBundleIdentifier = bundleIdentifier
        // The engine may still be on the previous change. That change then carries on to this app.
        guard !isApplyingVirtualKey else { return }
        isApplyingVirtualKey = true
        let startedIn = session
        var failures = 0
        while failures < 2 {
            let bundle = currentBundleIdentifier
            let wanted = virtualKey(for: bundle)
            guard wanted != currentVirtualKey || possiblyHeld.contains(where: { $0 != wanted }) else { break }
            let reloads = engineReloads
            let worked = await applyVirtualKey(wanted)
            guard session == startedIn else { return }
            // Try a failed change once more. Start counting again when there is something new to try.
            let isSameTry = bundle == currentBundleIdentifier && wanted == virtualKey(for: bundle) && reloads == engineReloads
            failures = worked || !isSameTry ? 0 : failures + 1
        }
        isApplyingVirtualKey = false
    }

    private func virtualKey(for bundleIdentifier: String?) -> String? {
        bundleIdentifier.flatMap { bundleToVKMapping[$0] }
    }

    /// - Returns: Whether the engine carried out every step.
    private func applyVirtualKey(_ wanted: String?) async -> Bool {
        let startedIn = session
        let reloadsBefore = engineReloads
        AppLogger.shared.log("🔀 [AppContextService] VK switch: \(currentVirtualKey ?? "none") → \(wanted ?? "none")")

        for key in possiblyHeld.sorted() where key != wanted {
            guard await sendFakeKeyAction(name: key, action: .release), session == startedIn else { return false }
            possiblyHeld.remove(key)
        }
        guard let wanted else {
            currentVirtualKey = nil
            return true
        }

        possiblyHeld.insert(wanted)
        currentVirtualKey = nil
        guard await sendFakeKeyAction(name: wanted, action: .press) else { return false }
        // A reload in the meantime may have let go of the key. The caller then presses it again.
        if session == startedIn, engineReloads == reloadsBefore { currentVirtualKey = wanted }
        return true
    }

    /// - Returns: Whether the engine took the action. A release of a key that it no longer has counts.
    private func sendFakeKeyAction(name: String, action: KanataTCPClient.FakeKeyAction) async -> Bool {
        if let actionSender {
            return await actionSender(name, action)
        }
        guard let client = tcpClient else {
            AppLogger.shared.warn("⚠️ [AppContextService] No TCP client, skipping \(action.rawValue) for \(name)")
            return false
        }

        let result = await client.actOnFakeKey(name: name, action: action)

        switch result {
        case .success:
            AppLogger.shared.log("✅ [AppContextService] \(action.rawValue) \(name)")
            return true
        case let .error(msg):
            AppLogger.shared.warn("⚠️ [AppContextService] \(action.rawValue) \(name) failed: \(msg)")
            return action == .release
        case let .networkError(msg):
            AppLogger.shared.warn("⚠️ [AppContextService] \(action.rawValue) \(name) network error: \(msg)")
            return false
        }
    }
}

// MARK: - Test Support

#if DEBUG
    public extension AppContextService {
        /// For testing: directly set the bundle to VK mapping
        func setMappings(_ mappings: [String: String]) {
            bundleToVKMapping = mappings
        }

        /// For testing: what `start()` does to work left over from an earlier engine
        func simulateNewSession() {
            beginSession()
        }

        /// For testing: the user is in another app, and the service has not acted on it yet
        func simulateLeaving(for bundleIdentifier: String?) {
            currentBundleIdentifier = bundleIdentifier
        }

        /// For testing: simulate an app activation
        func simulateAppActivation(bundleIdentifier: String?) async {
            await handleAppActivation(bundleIdentifier: bundleIdentifier)
        }
    }
#endif
