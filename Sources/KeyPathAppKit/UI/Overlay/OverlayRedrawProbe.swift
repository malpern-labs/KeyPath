import SwiftUI

/// Counts how many times each key is drawn. A test or a measuring tool puts
/// one in the environment; the app never does, so it costs nothing there.
///
/// The count is the overlay's speed in a form that does not depend on the
/// Mac: a press should draw one key, a layer change each key once.
@MainActor
final class OverlayRedrawProbe {
    private(set) var counts: [UInt16: Int] = [:]

    var total: Int {
        counts.values.reduce(0, +)
    }

    func record(_ keyCode: UInt16) {
        counts[keyCode, default: 0] += 1
    }

    func reset() {
        counts = [:]
    }
}

extension EnvironmentValues {
    @Entry var overlayRedrawProbe: OverlayRedrawProbe?
}
