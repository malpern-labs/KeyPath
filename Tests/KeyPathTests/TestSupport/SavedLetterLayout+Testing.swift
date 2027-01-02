import Foundation
@testable import KeyPathAppKit

extension KeymapPreferences {
    /// What an earlier run of KeyPath left behind. In the app only the rules can write this.
    static func testSave(_ id: String, includePunctuation: Bool, to defaults: UserDefaults) {
        let old = defaults.string(forKey: "overlayKeymapIncludePunctuation") ?? "{}"
        var map = (try? JSONDecoder().decode([String: Bool].self, from: Data(old.utf8))) ?? [:]
        map[id] = includePunctuation
        defaults.set((try? JSONEncoder().encode(map)).map { String(decoding: $0, as: UTF8.self) }, forKey: "overlayKeymapIncludePunctuation")
        defaults.set(id, forKey: "activeKeymapId")
    }
}
