import Foundation
import KeyPathCore

/// Decides and logs diagnostic auto-fixes
@MainActor
final class RecoveryCoordinator {
    // MARK: - Auto-Fix Logic

    /// Determine if a diagnostic can be auto-fixed
    func canAutoFix(_ diagnostic: KanataDiagnostic) -> Bool {
        diagnostic.canAutoFix
    }

    /// Determine the auto-fix action type
    func autoFixActionType(_ diagnostic: KanataDiagnostic) -> AutoFixActionType? {
        guard diagnostic.canAutoFix else { return nil }

        switch diagnostic.category {
        case .configuration:
            return .resetConfig

        default:
            return nil
        }
    }

    /// Log auto-fix result
    func logAutoFixResult(_ action: AutoFixActionType, success: Bool) {
        switch action {
        case .resetConfig:
            if success {
                AppLogger.shared.log("🔧 [RecoveryCoordinator] Reset configuration to default")
            } else {
                AppLogger.shared.error("❌ [RecoveryCoordinator] Failed to reset config")
            }

        case .restartService:
            AppLogger.shared.log("🔧 [RecoveryCoordinator] Attempted to restart Kanata (success=\(success))")
        }
    }
}

/// Types of auto-fix actions
enum AutoFixActionType {
    case resetConfig
    case restartService
}
