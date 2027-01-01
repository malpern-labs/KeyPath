import Foundation
import KeyPathCore
import KeyPathRulesCore

extension MapperViewModel {
    // MARK: - Kanata Format Conversion (Delegated to KeyMappingFormatter)

    /// Convert layer name string to RuleCollectionLayer
    func layerFromString(_ name: String) -> RuleCollectionLayer {
        KeyMappingFormatter.layerFromString(name)
    }

    /// Convert KeySequence to kanata format string
    func convertSequenceToKanataFormat(_ sequence: KeySequence) -> String {
        KeyMappingFormatter.toKanataFormat(sequence)
    }

    /// The key being edited. Nil while another is being recorded.
    func currentInputKanataString() -> String? {
        inputSequence.map(convertSequenceToKanataFormat)
    }
}
