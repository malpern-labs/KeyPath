import AppKit
import KeyPathCore
import KeyPathInstallationWizard
import KeyPathPermissions
import SwiftUI

enum SettingsTab: Hashable, CaseIterable {
    case status
    case rules
    case onScreen
    case general
    case advanced

    var title: String {
        switch self {
        case .general: String(localized: "General", comment: "Settings tab")
        case .status: String(localized: "Status", comment: "Settings tab")
        case .rules: String(localized: "Rules", comment: "Settings tab")
        case .onScreen: String(localized: "On Screen", comment: "Settings tab: keyboard overlay and shortcut list")
        case .advanced: String(localized: "Advanced")
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .status: "gauge.with.dots.needle.bottom.50percent"
        case .rules: "list.bullet"
        case .onScreen: "keyboard.badge.eye"
        case .advanced: "wrench.and.screwdriver"
        }
    }

    static var visibleTabs: [SettingsTab] {
        allCases
    }
}

struct SettingsContainerView: View {
    @Environment(KanataViewModel.self) var kanataManager
    @State private var showingCapsWord = false
    @State private var sequencesEditState: SequencesEditState?
    @State private var selection: SettingsTab = .status
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var kanataManager = kanataManager

        TabView(selection: $selection) {
            StatusSettingsTabView()
                .tabItem {
                    Label("Status", systemImage: "gauge.with.dots.needle.bottom.50percent")
                        .accessibilityIdentifier("settings-tab-status")
                }
                .tag(SettingsTab.status)

            RulesTabView(sequencesEditState: $sequencesEditState)
                .tabItem {
                    Label("Rules", systemImage: "list.bullet")
                        .accessibilityIdentifier("settings-tab-rules")
                }
                .tag(SettingsTab.rules)

            OnScreenSettingsTabView()
                .tabItem {
                    Label("On Screen", systemImage: "keyboard.badge.eye")
                        .accessibilityIdentifier("settings-tab-on-screen")
                }
                .tag(SettingsTab.onScreen)

            GeneralSettingsTabView()
                .tabItem {
                    Label("General", systemImage: "gearshape")
                        .accessibilityIdentifier("settings-tab-general")
                }
                .tag(SettingsTab.general)

            AdvancedSettingsTabView()
                .tabItem {
                    Label("Advanced", systemImage: "wrench.and.screwdriver")
                        .accessibilityIdentifier("settings-tab-repair")
                }
                .tag(SettingsTab.advanced)
        }
        .controlSize(.regular)
        .accessibilityIdentifier("settings-window")
        .background(tabShortcutHandlers)
        // RuleSetupSheet owns cancellation and waits for any save in progress.
        .sheet(item: Binding(get: { kanataManager.pendingRuleSetup }, set: { _ in })) { session in
            RuleSetupSheet(session: session)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $kanataManager.showPrerequisiteResolutionDialog) {
            if let model = kanataManager.pendingPrerequisiteResolution {
                RulePrerequisiteResolutionDialog(
                    model: model,
                    onChoice: { choice in
                        kanataManager.resolvePrerequisiteResolution(with: choice)
                    },
                    onCancel: {
                        kanataManager.resolvePrerequisiteResolution(with: nil)
                    }
                )
                .interactiveDismissDisabled()
            }
        }
        .sheet(isPresented: $kanataManager.showDependentResolutionDialog) {
            if let model = kanataManager.pendingDependentResolution {
                RuleDependentResolutionDialog(
                    model: model,
                    onKeepEnabled: {
                        kanataManager.resolveDependentResolution(with: nil)
                    },
                    onDisableAnyway: {
                        kanataManager.resolveDependentResolution(
                            with: .disableAnyway
                        )
                    }
                )
                .interactiveDismissDisabled()
            }
        }
        .frame(
            minWidth: SettingsWindowFit.width,
            idealWidth: SettingsWindowFit.width,
            maxWidth: SettingsWindowFit.width,
            minHeight: 400,
            idealHeight: 700
        )
        .background(ResizableWindow())
        .background(WindowFitsTab(tab: selection, animated: !reduceMotion))
        .onAppear {
            LiveKeyboardOverlayController.shared.autoHideOnceForSettings()
            applyPendingSettingsNavigationIfNeeded()
        }
        .onDisappear {
            LiveKeyboardOverlayController.shared.settingsSheetChanged(isOpen: false)
            LiveKeyboardOverlayController.shared.resetSettingsAutoHideGuard()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsGeneral)) { _ in
            selection = .general
            SettingsNavigationCoordinator.shared.clearIfMatches(.openSettingsGeneral)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsOnScreen)) { _ in
            selection = .onScreen
            SettingsNavigationCoordinator.shared.clearIfMatches(.openSettingsOnScreen)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsStatus)) { _ in
            selection = .status
            SettingsNavigationCoordinator.shared.clearIfMatches(.openSettingsStatus)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsSystemStatus)) { _ in
            selection = .status
            SettingsNavigationCoordinator.shared.clearIfMatches(.openSettingsSystemStatus)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsLogs)) { _ in
            selection = .advanced
            SettingsNavigationCoordinator.shared.clearIfMatches(.openSettingsLogs)
        }
        .sheet(isPresented: $showingCapsWord) { CapsWordSettingsSection() }
        .onReceive(NotificationCenter.default.publisher(for: .openCapsWord)) { _ in
            selection = .rules
            showingCapsWord = true
            SettingsNavigationCoordinator.shared.clearIfMatches(.openCapsWord)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsRules)) { notification in
            selection = .rules
            if sequencesEditState == nil {
                sequencesEditState = SequencesEditState.requested(from: notification.userInfo, collections: kanataManager.ruleCollections)
            }
            SettingsNavigationCoordinator.shared.clearIfMatches(.openSettingsRules)
            AppLogger.shared.log("🎯 [Settings] Selected Rules tab target=\(notification.userInfo?[SettingsNavigationUserInfo.ruleCollectionTarget] as? String ?? "none")")
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsSimulator)) { _ in
            selection = .advanced
            SettingsNavigationCoordinator.shared.clearIfMatches(.openSettingsSimulator)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsAdvanced)) { _ in
            selection = .advanced
            SettingsNavigationCoordinator.shared.clearIfMatches(.openSettingsAdvanced)
        }
    }

    private var tabShortcutHandlers: some View {
        VStack {
            Button("") { selection = .status }
                .keyboardShortcut("1", modifiers: .command)
                .accessibilityIdentifier("settings-shortcut-status-button")
            Button("") { selection = .rules }
                .keyboardShortcut("2", modifiers: .command)
                .accessibilityIdentifier("settings-shortcut-rules-button")
            Button("") { selection = .onScreen }
                .keyboardShortcut("3", modifiers: .command)
                .accessibilityIdentifier("settings-shortcut-on-screen-button")
            Button("") { selection = .general }
                .keyboardShortcut("4", modifiers: .command)
                .accessibilityIdentifier("settings-shortcut-general-button")
            Button("") { selection = .advanced }
                .keyboardShortcut("5", modifiers: .command)
                .accessibilityIdentifier("settings-shortcut-repair-button")
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func applyPendingSettingsNavigationIfNeeded() {
        guard let request = SettingsNavigationCoordinator.shared.consumePendingRequest() else { return }
        switch request.notification {
        case .openSettingsGeneral:
            selection = .general
        case .openSettingsOnScreen:
            selection = .onScreen
        case .openCapsWord:
            selection = .rules
            showingCapsWord = true
        case .openSettingsRules:
            selection = .rules
            AppLogger.shared.log("🎯 [Settings] Applied pending Rules navigation target=\(request.userInfo?[SettingsNavigationUserInfo.ruleCollectionTarget] as? String ?? "none")")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                NotificationCenter.default.post(name: .openSettingsRules, object: nil, userInfo: request.userInfo)
            }
        case .openSettingsAdvanced, .openSettingsSimulator, .openSettingsLogs:
            selection = .advanced
        default:
            selection = .status
        }
    }
}

extension SettingsTab {
    var accessibilityId: String {
        switch self {
        case .status: "status"
        case .rules: "rules"
        case .onScreen: "on-screen"
        case .general: "general"
        case .advanced: "repair"
        }
    }
}
