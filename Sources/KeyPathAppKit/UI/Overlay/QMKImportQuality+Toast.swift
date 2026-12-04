import Foundation

extension QMKImportService.ImportQuality {
    func toast(for name: String) -> (message: String, type: KanataViewModel.ToastType, duration: TimeInterval) {
        switch self {
        case .high:
            (String(localized: "Imported \(name)"), .success, 3)
        case .limitedLabels:
            (String(localized: "Imported \(name) with limited key labels — keymap not available for this keyboard."), .warning, 7)
        case let .partial(percent):
            (String(localized: "Imported \(name) — \(percent)% of keys matched. Some keys may not highlight correctly."), .warning, 7)
        case let .unusable(percent):
            (String(localized: "Imported \(name) — only \(percent)% of keys matched. Layout may not be usable."), .error, 7)
        }
    }
}
