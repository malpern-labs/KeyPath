import Foundation
import KeyPathCore
import KeyPathInstallationWizard
import KeyPathRulesCore
import KeyPathWizardCore
import Observation
import SwiftUI

/// Presents runtime status, dialogs, and toasts to SwiftUI.
/// Rule views observe the settled state on RuleCollectionsManager directly.
@MainActor
@Observable
class KanataViewModel {
    var lastError: String? {
        manager.lastError
    }

    var reportedError: RuntimeCoordinator.ReportedError? {
        manager.reportedError
    }

    var ruleFailure: RuntimeCoordinator.ReportedError? {
        manager.ruleFailure
    }

    var ruleCollections: [RuleCollection] {
        manager.ruleCollectionsManager.committedRuleCollections
    }

    var customRules: [CustomRule] {
        manager.ruleCollectionsManager.committedCustomRules
    }

    var currentLayerName: String {
        manager.currentLayerName
    }

    /// Why the running session leaves Caps Lock rules inactive, if it does.
    var capsPausedMessage: String? {
        manager.serviceLifecycleCoordinator.sessionCapsPaused
    }

    /// macOS Secure Input is holding the keyboard and remapping resumes when it ends.
    var isPausedByMacOS: Bool {
        manager.serviceLifecycleCoordinator.secureInputPause != nil
    }

    /// The person turned remapping off, so a stopped runtime is not a fault.
    var isTurnedOff: Bool {
        manager.serviceLifecycleCoordinator.isTurnedOff
    }

    var isStarting: Bool {
        manager.serviceLifecycleCoordinator.isStartingKanata
    }

    /// Emergency stop state
    var emergencyStopWorked: Bool = false

    // Toast notifications
    var toastMessage: String?
    var toastType: ToastType = .success
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    /// Counts edits that left the saved rules as they were. An editor that keeps its
    /// own copy of a choice reloads when this changes.
    private(set) var refusedEdits = 0

    /// A control that moved at once goes back when its change is refused before it starts.
    func resetRefusedControls() {
        refusedEdits += 1
    }

    var pendingRuleSetup: RuleSetupSession? {
        manager.pendingRuleSetup
    }

    var pendingPrerequisiteResolution: RulePrerequisiteDialogModel? {
        manager.pendingPrerequisiteResolution
    }

    var showPrerequisiteResolutionDialog: Bool {
        get { pendingPrerequisiteResolution != nil }
        set {
            if !newValue, pendingPrerequisiteResolution != nil { resolvePrerequisiteResolution(with: nil) }
        }
    }

    var pendingDependentResolution: RuleDependentResolutionDialogModel? {
        manager.pendingDependentResolution
    }

    var showDependentResolutionDialog: Bool {
        get { pendingDependentResolution != nil }
        set {
            if !newValue, pendingDependentResolution != nil { resolveDependentResolution(with: nil) }
        }
    }

    enum ToastType {
        case success
        case error
        case info
        case warning
    }

    // MARK: - Private Properties

    @ObservationIgnored private let manager: RuntimeCoordinator

    // MARK: - Manager Access

    /// Provides access to the underlying RuntimeCoordinator for business logic components
    /// Use this sparingly - only when business logic components need direct manager access
    var underlyingManager: RuntimeCoordinator {
        manager
    }

    // MARK: - Initialization

    init(manager: RuntimeCoordinator) {
        self.manager = manager
        manager.onWarning = { [weak self] warning in self?.showRuntimeWarning(warning) }
        if let warning = manager.lastWarning {
            showRuntimeWarning(warning)
        }
    }

    deinit {
        toastTask?.cancel()
    }

    private func showRuntimeWarning(_ warning: String) {
        // Conflict warnings need more reading time.
        showToast(warning, type: .warning, duration: warning.contains("conflicts") ? 10.0 : 5.0)
    }

    // MARK: - Rule Collection Actions

    private func edit<Result>(_ change: () async -> Result) async -> Result {
        let (saves, failure) = (manager.ruleCollectionsManager.ruleSaves, ruleFailure)
        let result = await change()
        // Count saves, not differences: the same value can be saved again, and an
        // edit first picks up rules that were changed elsewhere.
        if manager.ruleCollectionsManager.ruleSaves == saves || ruleFailure != failure { refusedEdits += 1 }
        return result
    }

    /// Failed saves show their own window. This covers the refusals that don't.
    private func showRefusal(_ error: Error?, unlessReportedSince before: RuntimeCoordinator.ReportedError?) {
        guard let error, !(error is CancellationError), ruleFailure == before else { return }
        showToast(error.localizedDescription, type: .error)
    }

    func catalogUpdatePreviews() -> [CatalogUpdatePreview] {
        manager.catalogUpdatePreviews()
    }

    func applyCatalogUpdate(_ preview: CatalogUpdatePreview) async -> CatalogUpdateApplicationResult {
        await manager.applyCatalogUpdate(preview)
    }

    func batchEnableCollections(_ ids: [UUID]) async {
        await manager.batchEnableCollections(ids: ids)
    }

    func toggleRuleCollection(_ id: UUID, enabled: Bool) async {
        let reported = ruleFailure
        let result = await manager.ruleCollectionsManager.toggleCollectionResult(id: id, isEnabled: enabled)
        manager.refreshRuleMappings()

        guard result.success else {
            showRefusal(result.error, unlessReportedSince: reported)
            return
        }

        let collection = ruleCollections.first { $0.id == id }
        let collectionName = collection?.name ?? String(localized: "Collection", comment: "Fallback name in a toast")

        if enabled, showMissingLeaderHint(for: collection?.configuration.sequencesConfig) { return }

        // Special handling for macOS Function Keys
        if id == RuleCollectionIdentifier.macFunctionKeys {
            if enabled {
                // Automatically enable "Use F1, F2, etc. as standard function keys" in macOS
                // This is required for Kanata to intercept F10/F11/F12 and remap to volume keys
                let wasSet = await setMacOSFunctionKeyMode(useStandardFKeys: true)
                if wasSet {
                    showToast(String(localized: "Function Keys enabled — macOS setting updated automatically"), type: .success, duration: 5.0)
                } else {
                    showToast(String(localized: "Function Keys enabled"), type: .success)
                }
            } else {
                // When disabling, we leave the macOS setting as-is (user may want to keep it)
                showToast(String(localized: "Function Keys disabled"), type: .info)
            }
            return
        }

        // Special message for Home Row Mods
        if id == RuleCollectionIdentifier.homeRowMods {
            if enabled {
                showToast(String(localized: "Home Row Mods enabled - tap keys for letters, hold for modifiers"), type: .success)
            } else {
                showToast(String(localized: "Home Row Mods disabled"), type: .info)
            }
        } else {
            if enabled {
                showToast(String(localized: "\(collectionName) enabled"), type: .success)
            } else {
                showToast(String(localized: "\(collectionName) disabled"), type: .info)
            }
        }
    }

    /// Turn a pack off. `PackInstaller` and the manager ask what there is to ask; a failure is shown here.
    func turnOffPack(_ packID: String) async {
        let (reported, rules) = (ruleFailure, manager.ruleCollectionsManager)
        do {
            try await PackInstaller.shared.uninstall(packID: packID, manager: rules, installedPackTracker: rules.installedPackTracker)
        } catch {
            showRefusal(error, unlessReportedSince: reported)
        }
        manager.refreshRuleMappings()
    }

    /// Turn a pack on, with the packs it needs. Nil when it could not be, which has then been shown.
    func turnOnPack(_ pack: Pack, turningOnFirst needed: [Pack] = []) async -> PackInstaller.SwitchResult? {
        let (reported, rules) = (ruleFailure, manager.ruleCollectionsManager)
        defer { manager.refreshRuleMappings() }
        do {
            return try await PackInstaller.shared.turnOnFromSwitch(
                pack, turningOnFirst: needed, manager: rules, installedPackTracker: rules.installedPackTracker
            )
        } catch {
            showRefusal(error, unlessReportedSince: reported)
            return nil
        }
    }

    /// Set macOS "Use F1, F2, etc. keys as standard function keys" preference
    /// - Parameter useStandardFKeys: true to use standard F-keys, false for media keys
    /// - Returns: true if the setting was changed, false if it was already set or failed
    private func setMacOSFunctionKeyMode(useStandardFKeys: Bool) async -> Bool {
        let currentValue = CFPreferencesCopyValue(
            "com.apple.keyboard.fnState" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? Bool ?? false

        if currentValue == useStandardFKeys {
            AppLogger.shared.log("🎹 [KanataViewModel] macOS fnState already set to \(useStandardFKeys)")
            return false
        }

        // `defaults write -g com.apple.keyboard.fnState -bool …`, in the same domain the read above uses.
        CFPreferencesSetValue(
            "com.apple.keyboard.fnState" as CFString,
            useStandardFKeys as CFBoolean,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        guard CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            AppLogger.shared.warn("⚠️ [KanataViewModel] Failed to set macOS fnState")
            return false
        }
        AppLogger.shared.log("🎹 [KanataViewModel] Set macOS fnState to \(useStandardFKeys)")
        return true
    }

    func removeCustomRule(_ id: UUID) async {
        // The rule goes from every list, or the manager has shown why not.
        _ = await manager.removeCustomRule(withID: id)
    }

    func saveCustomRule(_ rule: CustomRule) async {
        guard await manager.saveCustomRule(rule) else { return }
        showToast(String(localized: "Rule saved"), type: .success)
    }

    func toggleCustomRule(_ id: UUID, enabled: Bool) async {
        let reported = ruleFailure
        let result = await manager.ruleCollectionsManager.toggleCustomRule(id: id, isEnabled: enabled)
        manager.refreshRuleMappings()
        guard let result else { return }
        guard result.success else {
            showRefusal(result.error, unlessReportedSince: reported)
            return
        }

        SoundManager.shared.playTinkSound()
        let rule = customRules.first { $0.id == id }
        let ruleName = rule?.displayTitle ?? String(localized: "Rule", comment: "Fallback name in a toast")
        if enabled {
            showToast(String(localized: "\(ruleName) enabled"), type: .success)
        } else {
            showToast(String(localized: "\(ruleName) disabled"), type: .info)
        }
    }

    @discardableResult
    func addRuleCollection(_ collection: RuleCollection) async -> Bool {
        await manager.addRuleCollection(collection)
    }

    func updateCollectionOutput(_ id: UUID, output: String) async {
        await edit { await manager.updateCollectionOutput(id: id, output: output) }
    }

    func updateCollectionTapOutput(_ id: UUID, tapOutput: String) async {
        await edit { await manager.updateCollectionTapOutput(id: id, tapOutput: tapOutput) }
    }

    func updateCollectionHoldOutput(_ id: UUID, holdOutput: String) async {
        await edit { await manager.updateCollectionHoldOutput(id: id, holdOutput: holdOutput) }
    }

    func updateCollectionLayerPreset(_ id: UUID, presetId: String) async {
        await edit { await manager.updateCollectionLayerPreset(id, presetId: presetId) }
    }

    func updateWindowKeyConvention(_ id: UUID, convention: WindowKeyConvention) async {
        await edit { await manager.updateWindowKeyConvention(id, convention: convention) }
    }

    func updateFunctionKeyMode(_ id: UUID, mode: FunctionKeyMode) async {
        await edit { await manager.updateFunctionKeyMode(id, mode: mode) }
    }

    @discardableResult
    func updateHomeRowModsConfig(collectionId: UUID, config: HomeRowModsConfig, expected: HomeRowModsConfig? = nil) async -> HomeRowModsConfig {
        let wasNewlyEnabled = await edit { await manager.updateHomeRowModsConfig(collectionId: collectionId, config: config, expected: expected) }
        let persistedConfig = Self.persistedHomeRowModsConfig(
            collectionId: collectionId,
            collections: ruleCollections
        )
        AppLogger.shared.log(
            "🧪 [QA] Persisted Home Row Mods config collection=\(collectionId.uuidString) mode=\(config.holdMode.rawValue) keys=\(config.enabledKeys.sorted().joined(separator: ",")) tapWindow=\(config.timing.tapWindow) holdDelay=\(config.timing.holdDelay)"
        )
        if wasNewlyEnabled {
            let name = ruleCollections.first(where: { $0.id == collectionId })?.name ?? String(localized: "Collection", comment: "Fallback name in a toast")
            showToast(String(localized: "Turned on \(name)"), type: .success)
        }
        return persistedConfig
    }

    static func persistedHomeRowModsConfig(
        collectionId: UUID,
        collections: [RuleCollection]
    ) -> HomeRowModsConfig {
        collections
            .first(where: { $0.id == collectionId })?
            .configuration.homeRowModsConfig
            ?? RuleCollectionCatalog().defaultCollections()
            .first(where: { $0.id == collectionId })?
            .configuration.homeRowModsConfig
            ?? HomeRowModsConfig()
    }

    func updateHomeRowLayerTogglesConfig(collectionId: UUID, config: HomeRowLayerTogglesConfig) async {
        let wasNewlyEnabled = await edit { await manager.updateHomeRowLayerTogglesConfig(collectionId: collectionId, config: config) }
        if wasNewlyEnabled {
            let name = ruleCollections.first(where: { $0.id == collectionId })?.name ?? String(localized: "Collection", comment: "Fallback name in a toast")
            showToast(String(localized: "Turned on \(name)"), type: .success)
        }
    }

    func updateChordGroupsConfig(collectionId: UUID, config: ChordGroupsConfig) async {
        let wasNewlyEnabled = await edit { await manager.updateChordGroupsConfig(collectionId: collectionId, config: config) }
        if wasNewlyEnabled {
            let name = ruleCollections.first(where: { $0.id == collectionId })?.name ?? String(localized: "Collection", comment: "Fallback name in a toast")
            showToast(String(localized: "Turned on \(name)"), type: .success)
        }
    }

    /// “Save Anyway” and “Turn On Anyway” keep the paths, but only Leader can start them.
    private func showMissingLeaderHint(for config: SequencesConfig?) -> Bool {
        guard let config, !config.sequences.isEmpty,
              !manager.ruleCollectionsManager.preferencesService.leaderKeyPreference.enabled else { return false }
        showToast(String(localized: "Turn on Leader Key in Rules to use your sequences."), type: .info)
        return true
    }

    func updateSequencesConfig(collectionId: UUID, config: SequencesConfig) async -> Bool {
        let wasEnabled = ruleCollections.contains { $0.id == collectionId && $0.isEnabled }
        guard await manager.updateSequencesConfig(collectionId: collectionId, config: config) else { return false }
        if showMissingLeaderHint(for: config) { return true }
        if !wasEnabled {
            let name = ruleCollections.first(where: { $0.id == collectionId })?.name ?? String(localized: "Collection", comment: "Fallback name in a toast")
            showToast(String(localized: "Turned on \(name)"), type: .success)
        }
        return true
    }

    func updateLauncherConfig(_ collectionId: UUID, config: LauncherGridConfig) async {
        let wasNewlyEnabled = await edit { await manager.updateLauncherConfig(collectionId: collectionId, config: config) }
        if wasNewlyEnabled {
            let name = ruleCollections.first(where: { $0.id == collectionId })?.name ?? String(localized: "Collection", comment: "Fallback name in a toast")
            showToast(String(localized: "Turned on \(name)"), type: .success)
        }
    }

    func updateAutoShiftSymbolsConfig(collectionId: UUID, config: AutoShiftSymbolsConfig) async {
        let wasNewlyEnabled = await edit { await manager.updateAutoShiftSymbolsConfig(collectionId: collectionId, config: config) }
        if wasNewlyEnabled {
            let name = ruleCollections.first(where: { $0.id == collectionId })?.name ?? String(localized: "Collection", comment: "Fallback name in a toast")
            showToast(String(localized: "Turned on \(name)"), type: .success)
        }
    }

    func updateKeyRepeatControlConfig(collectionId: UUID, config: KeyRepeatControlConfig) async {
        let wasNewlyEnabled = await edit { await manager.updateKeyRepeatControlConfig(collectionId: collectionId, config: config) }
        if wasNewlyEnabled {
            let name = ruleCollections.first(where: { $0.id == collectionId })?.name ?? String(localized: "Collection", comment: "Fallback name in a toast")
            showToast(String(localized: "Turned on \(name)"), type: .success)
        }
    }

    func updateWindowSnappingActivationMode(collectionId: UUID, mode: WindowSnappingActivationMode) async -> String? {
        await edit { await manager.updateWindowSnappingActivationMode(collectionId: collectionId, mode: mode) }
    }

    /// Update the leader key for all collections that use momentary activation
    func updateLeaderKey(_ newKey: String) async {
        await manager.updateLeaderKey(newKey)
    }

    @discardableResult
    func applyShortcutListGenerationInput(_ input: ShortcutListGenerationInput) async -> Bool {
        await manager.applyShortcutListGenerationInput(input)
    }

    @discardableResult
    func applyDeviceSelections(_ selections: [DeviceSelection]) async -> Bool {
        await manager.applyDeviceSelections(selections)
    }

    func isCompletelyInstalled() -> Bool {
        manager.isCompletelyInstalled()
    }

    func createDefaultUserConfigIfMissing() async -> Bool {
        await manager.createDefaultUserConfigIfMissing()
    }

    func openFileInZed(_ path: String) {
        Task { await manager.openFileInZed(path) }
    }

    func backupFailedConfigAndApplySafe(failedConfig: String, mappings: [KeyMapping]) async throws
        -> String
    {
        try await manager.backupFailedConfigAndApplySafe(failedConfig: failedConfig, mappings: mappings)
    }

    func autoFixDiagnostic(_ diagnostic: KanataDiagnostic) async {
        _ = await manager.autoFixDiagnostic(diagnostic)
    }

    func resetToDefaultConfig() async throws {
        try await manager.resetToDefaultConfig()
    }

    func createPreEditBackup() -> Bool {
        manager.createPreEditBackup()
    }

    var configPath: String {
        manager.configPath
    }

    // MARK: - Service Maintenance Actions

    func inspectSystemContext() async -> SystemContext {
        await manager.inspectSystemContext()
    }

    func uninstall(deleteConfig: Bool) async -> InstallerReport {
        await manager.uninstall(deleteConfig: deleteConfig)
    }

    // MARK: - Service Controls

    func startKanata(reason: String = "User action") async -> Bool {
        await manager.startKanata(reason: reason)
    }

    func stopKanata(reason: String) async -> Bool {
        await manager.stopKanata(reason: reason)
    }

    /// Stop because the person asked.
    func turnOff(reason: String) async -> Bool {
        await manager.turnOff(reason: reason)
    }

    /// Switch to a different layer via Kanata TCP command.
    /// Returns true if the layer was changed successfully.
    func changeLayer(_ layerName: String) async -> Bool {
        await manager.changeLayer(layerName)
    }

    // MARK: - Toast Notifications

    private func showToast(_ message: String, type: ToastType, duration: TimeInterval = 3.0) {
        toastTask?.cancel()
        toastMessage = message
        toastType = type

        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    func restartKanata(reason: String = "User action") async -> Bool {
        await manager.restartKanata(reason: reason)
    }

    func setCapsSelection(_ selection: SessionCapsSelection?, automaticSetupDisabled: Bool? = nil,
                          selectedKeyboardOnly: Bool? = nil) async -> Bool
    {
        await manager.setCapsSelection(selection, automaticSetupDisabled: automaticSetupDisabled,
                                       selectedKeyboardOnly: selectedKeyboardOnly)
    }

    func setCapsExcludedKeyboardIDs(_ ids: Set<String>) async -> Bool {
        await manager.setCapsExcludedKeyboardIDs(ids)
    }

    func currentRuntimeStatus() async -> RuntimeStatus {
        await manager.currentRuntimeStatusInternal()
    }

    // MARK: - Rule Conflict Resolution

    func resolvePrerequisiteResolution(
        with choice: RulePrerequisiteResolutionChoice?
    ) {
        manager.resolvePrerequisiteResolution(with: choice)
    }

    func resolveDependentResolution(
        with choice: RuleDependentResolutionChoice?
    ) {
        manager.resolveDependentResolution(with: choice)
    }
}
