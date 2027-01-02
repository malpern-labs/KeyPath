import Foundation

extension LiveKeyboardOverlayController {
    // MARK: - App-Scoped Suppression

    var isAppSuppressed: Bool {
        holds.contains(.otherApp)
    }

    func suppressForApp() {
        guard !isAppSuppressed else { return }
        hide(for: .otherApp)
    }

    func restoreFromAppSuppression() {
        restore(after: .otherApp)
    }
}
