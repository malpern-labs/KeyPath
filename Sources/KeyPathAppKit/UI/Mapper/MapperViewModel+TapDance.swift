import Foundation

extension MapperViewModel {
    // MARK: - Tap-Dance Steps (Triple, Quad, etc.)

    /// Add next tap-dance step (Triple Tap, Quad Tap, etc.)
    func addTapDanceStep() {
        advancedBehavior.addTapDanceStep()
    }

    /// Remove tap-dance step at index
    func removeTapDanceStep(at index: Int) {
        advancedBehavior.removeTapDanceStep(at: index)
    }
}
