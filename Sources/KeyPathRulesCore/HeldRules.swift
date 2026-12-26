import Foundation

/// Finished rules that aren't in a public release yet. A Debug build, which
/// `Scripts/quick-deploy.sh` installs, has them. Any other build leaves them out, so a
/// release can't show one by forgetting a step. Why each is held, and until when, is in
/// `docs/planning/keypath-1.7.md`.
package enum HeldRules {
    /// The one list, with the words people would know each rule by besides its name. Empty it
    /// (`[:]`) to release everything. `Scripts/check-held-rules.py` reads it too, and stops a
    /// release or a guide publication that names one of these.
    private static let rules: [UUID: [String]] = [
        RuleCollectionIdentifier.windowManagerMenu: ["AeroSpace", "OmniWM", "Spaceman"]
    ]

    package static let all = Set(rules.keys)

    // What this build leaves out.
    #if DEBUG
        package static let hidden: Set<UUID> = []
    #else
        package static let hidden = all
    #endif

    /// Saved rules without the hidden ones, and those apart as they were written. A build
    /// that doesn't show a rule must not need to understand it, change it or lose it.
    static func split(_ saved: Data, hiding hidden: Set<UUID>) -> (shown: Data, held: [Any]) {
        guard !hidden.isEmpty, let json = try? JSONSerialization.jsonObject(with: saved) else { return (saved, []) }
        var file = json as? [String: Any]
        guard let rules = (file?["collections"] ?? json) as? [Any] else { return (saved, []) }
        let isHeld: (Any) -> Bool = { rule in
            ((rule as? [String: Any])?["id"] as? String).flatMap(UUID.init(uuidString:)).map(hidden.contains) ?? false
        }
        let held = rules.filter(isHeld)
        let others = rules.filter { !isHeld($0) }
        file?["collections"] = others
        guard !held.isEmpty, let shown = try? JSONSerialization.data(withJSONObject: file ?? others) else { return (saved, []) }
        return (shown, held)
    }

    /// Put held rules back into a file that is about to be saved.
    static func adding(_ held: [Any], to encoded: Data) throws -> Data {
        guard !held.isEmpty, var file = try JSONSerialization.jsonObject(with: encoded) as? [String: Any],
              let rules = file["collections"] as? [Any]
        else { return encoded }
        file["collections"] = rules + held
        return try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys])
    }
}
