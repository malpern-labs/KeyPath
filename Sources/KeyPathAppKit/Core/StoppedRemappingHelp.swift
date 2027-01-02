import Foundation
import KeyPathWizardCore

/// Where KeyPath sends someone when remapping isn't running and should be.
@MainActor
enum StoppedRemappingHelp {
    enum Place: Equatable {
        case setup, status
    }

    /// Setup can't change rules KeyPath refuses, or put Caps Lock back. Status says what to do.
    static func place(lifecycle: ServiceLifecycleCoordinator?) -> Place {
        lifecycle?.startRefusal() == nil ? .setup : .status
    }

    static func open(lifecycle: ServiceLifecycleCoordinator?, targetPage: WizardPage? = nil) {
        switch place(lifecycle: lifecycle) {
        case .status:
            openPreferencesTab(.openSettingsSystemStatus)
        case .setup:
            NotificationCenter.default.post(
                name: .showWizard, object: nil, userInfo: targetPage.map { ["targetPage": $0] }
            )
        }
    }
}
