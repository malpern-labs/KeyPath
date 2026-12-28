import SwiftUI

/// The edition shown in the atlas. Override keys are macOS virtual key codes,
/// independent of the current user's layout and mapped output.
struct AtlasPrint: Codable, Equatable {
    struct Paint: Codable, Equatable {
        let base: String
        let ink: String
    }

    let kana: Bool
    let overrides: [String: Paint]
    let symbols: [String: String]
    let teaKeys: [UInt16]?

    private static let hiragana = Dictionary(uniqueKeysWithValues: zip(
        "QWERTYUIOPASDFGHJKLZXCVBNM1234567890-,./;[]",
        "たていすかんなにらせちとしはきくまのりつさそひこみもぬふあうえおやゆよわほねるめれ゛゜"
    ))

    func secondary(_ label: String) -> String? {
        guard kana, label.count == 1, let character = label.uppercased().first else { return nil }
        return Self.hiragana[character].map(String.init)
    }
}

extension GMKColorway {
    static var picker: [GMKColorway] {
        all.filter { $0.id == "default" || $0.atlas != nil }
    }

    func paint(code: UInt16, modifier: Bool) -> AtlasPrint.Paint? {
        guard let atlas else { return nil }
        if let custom = atlas.overrides[String(code)] { return custom }
        switch code {
        case 53, 36, 76: return .init(base: accentBase, ink: accentLegend)
        // Space, F1–4 and F9–12 match the letters, even for wide keys.
        case 49, 122, 120, 99, 118, 101, 109, 103, 111:
            return .init(base: alphaBase, ink: alphaLegend)
        case 96, 97, 98, 100, 48, 51, 54 ... 63, 114 ... 117, 119, 121, 123 ... 126:
            return .init(base: modBase, ink: modLegend)
        default:
            return modifier ? .init(base: modBase, ink: modLegend) : .init(base: alphaBase, ink: alphaLegend)
        }
    }
}
