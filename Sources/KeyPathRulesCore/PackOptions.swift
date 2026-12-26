import Foundation

/// A pack's options, read and changed by name in their saved form.
///
/// Working on the saved form means an option the app gains is available here
/// without being listed: only names that need a friendlier word, or that are
/// the app's own bookkeeping, appear below.
public enum PackOptions {
    public struct Option: Codable, Equatable, Sendable {
        public let name: String
        /// The current value as `configure --setting name=value` takes it.
        public let value: String
        public let choices: [String]
    }

    public struct Problem: LocalizedError, Equatable {
        public let message: String

        package init(message: String) {
            self.message = message
        }

        public var errorDescription: String? {
            message
        }
    }

    /// The app's own bookkeeping, and the menus a choice is made from.
    package static let notOptions: Set<String> = [
        "type", "inputKey", "presetOptions", "tapOptions", "holdOptions", "presets",
        "showAdvanced", "showExpertTiming", "hasSeenWelcome", "hasUserSelectedHoldMode",
        "activeGroupID", "pathsStartAfterLeader", "tapRestoration"
    ]

    /// Saved name, and the name used here.
    private static let friendlyNames = [
        "selectedOutput": "key", "selectedTapOutput": "tap", "selectedHoldOutput": "hold",
        "selectedPresetId": "preset"
    ]

    /// Options kept beside the configuration rather than in it.
    private static let collectionFields = ["windowKeyConvention", "windowSnappingActivationMode", "functionKeyMode"]

    private static let fixedChoices: [String: [String]] = [
        "holdMode": ["modifiers", "layers"],
        "layerToggleMode": ["whileHeld", "toggle"],
        "toggleMode": ["whileHeld", "toggle"],
        "oppositeHandMode": ["off", "press", "release"],
        "timingMode": ["basic", "precision"],
        "shiftPause": ["standard", "shorter", "disabled"],
        "keySelection": ["both", "leftOnly", "rightOnly", "custom"],
        "activationMode": ["holdHyper", "leaderSequence"],
        "hyperTriggerMode": ["tap", "hold"],
        "windowKeyConvention": WindowKeyConvention.allCases.map(\.rawValue),
        "windowSnappingActivationMode": ["leader", "quickLauncher"],
        "functionKeyMode": FunctionKeyMode.allCases.map(\.rawValue)
    ]

    public static func list(for collection: RuleCollection) throws -> [Option] {
        try leaves(form(of: collection)).map { path, value in
            Option(name: friendlyNames[path] ?? path, value: text(value), choices: choices(for: path, in: collection))
        }
        .sorted { $0.name < $1.name }
    }

    /// The collection with every change made, or an error naming the first one
    /// that can't be. Nothing is adjusted quietly: a value KeyPath would clamp is refused.
    public static func applying(_ changes: [(name: String, value: String)], to collection: RuleCollection) throws -> RuleCollection {
        var form = try form(of: collection)
        let known = Set(leaves(form).map(\.0))
        var wanted: [(path: String, name: String, value: Any)] = []
        for change in changes {
            let path = savedName(change.name)
            let parent = path.split(separator: ".").dropLast().joined(separator: ".")
            let isEntry = known.contains(parent) && value(at: parent, in: form) is [String: Any]
            guard known.contains(path) || isEntry else {
                let names = try list(for: collection).map(\.name)
                throw Problem(message: names.isEmpty
                    ? "\(collection.name) has no options."
                    : "\(collection.name) has no option “\(change.name)”. Its options are: \(names.joined(separator: ", ")).")
            }
            let new = try parse(change.value, like: value(at: path, in: form), name: change.name)
            set(new, at: path, in: &form)
            wanted.append((path, change.name, new))
        }
        // Which keys and which hand say the same thing two ways, as in the app.
        let changed = Set(wanted.map(\.path))
        if form["keySelection"] != nil, changed.contains("keySelection") != changed.contains("enabledKeys") {
            if changed.contains("enabledKeys") {
                form["keySelection"] = KeySelection.custom.rawValue
            } else if let hand = (form["keySelection"] as? String).flatMap(KeySelection.init(rawValue:)), hand != .custom {
                form["enabledKeys"] = Array(hand.enabledKeys)
            }
        }

        var updated = collection
        do {
            try read(form, into: &updated)
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem(message: refusal(of: wanted, for: collection))
        }
        let kept = try PackOptions.form(of: updated)
        for item in wanted {
            guard let now = value(at: item.path, in: kept), same(now, item.value) else {
                throw Problem(message: refusal(of: [item], for: collection))
            }
        }
        try check(updated)
        return settled(updated, from: collection)
    }

    // MARK: - Saved form

    private static func form(of collection: RuleCollection) throws -> [String: Any] {
        let data = try JSONEncoder().encode(collection.configuration)
        var form = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        // Unset choices are left out when saved; they are still options.
        switch collection.configuration {
        case .singleKeyPicker: form["selectedOutput"] = form["selectedOutput"] ?? ""
        case let .tapHoldPicker(config):
            form["selectedTapOutput"] = form["selectedTapOutput"] ?? ""
            form["selectedHoldOutput"] = form["selectedHoldOutput"] ?? ""
            if config.capsWord == nil {
                form["capsWord"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CapsWordOptions()))
            }
        case .layerPresetPicker: form["selectedPresetId"] = form["selectedPresetId"] ?? ""
        case .homeRowMods: form["shiftPause"] = form["shiftPause"] ?? HomeRowShiftPause.standard.rawValue
        case .list, .table, .homeRowLayerToggles, .chordGroups, .sequences, .launcherGrid, .autoShiftSymbols, .keyRepeatControl:
            break
        }
        form["windowKeyConvention"] = collection.windowKeyConvention?.rawValue
        if collection.id == RuleCollectionIdentifier.windowSnapping {
            form["windowKeyConvention"] = (collection.windowKeyConvention ?? .standard).rawValue
            form["windowSnappingActivationMode"] = (collection.windowSnappingActivationMode ?? .leader).rawValue
        }
        if collection.id == RuleCollectionIdentifier.macFunctionKeys {
            form["functionKeyMode"] = (collection.functionKeyMode ?? .media).rawValue
        }
        return form
    }

    private static func read(_ form: [String: Any], into collection: inout RuleCollection) throws {
        var form = form
        for name in ["selectedOutput", "selectedTapOutput", "selectedHoldOutput", "selectedPresetId"] where form[name] as? String == "" {
            form[name] = nil
        }
        if let raw = form["windowKeyConvention"] as? String { collection.windowKeyConvention = WindowKeyConvention(rawValue: raw) }
        if let raw = form["windowSnappingActivationMode"] as? String {
            collection.windowSnappingActivationMode = WindowSnappingActivationMode(rawValue: raw)
        }
        if let raw = form["functionKeyMode"] as? String { collection.functionKeyMode = FunctionKeyMode(rawValue: raw) }
        for name in collectionFields {
            form[name] = nil
        }
        let data = try JSONSerialization.data(withJSONObject: form)
        collection.configuration = try JSONDecoder().decode(RuleCollectionConfiguration.self, from: data)
    }

    /// What the app does along with a choice, so both leave the same rules.
    private static func settled(_ collection: RuleCollection, from old: RuleCollection) -> RuleCollection {
        var collection = collection
        switch collection.configuration {
        case let .singleKeyPicker(config):
            if let output = config.selectedOutput, output != old.configuration.singleKeyPickerConfig?.selectedOutput {
                collection.choose(output)
            }
        case var .homeRowMods(config):
            if config.holdMode != old.configuration.homeRowModsConfig?.holdMode {
                config.hasUserSelectedHoldMode = true
                collection.configuration = .homeRowMods(config)
            }
        case let .tapHoldPicker(config):
            guard let before = old.configuration.tapHoldPickerConfig, config.selectedTapOutput != before.selectedTapOutput else { break }
            var options = config.capsWord ?? CapsWordOptions()
            options.tapRestoration = config.selectedTapOutput == CapsWordOptions.tapOutput
                ? .init(output: before.selectedTapOutput, wasEnabled: true) : nil
            collection.configuration.updateCapsWordOptions(options)
        case .list, .table, .homeRowLayerToggles, .chordGroups, .sequences, .layerPresetPicker, .launcherGrid,
             .autoShiftSymbols, .keyRepeatControl:
            break
        }
        if let convention = collection.windowKeyConvention, convention != old.windowKeyConvention {
            collection.mappings = RuleCollectionCatalog.windowMappings(for: convention)
        }
        if let mode = collection.functionKeyMode, mode != old.functionKeyMode {
            collection.mappings = RuleCollectionCatalog.functionKeyMappings(for: mode)
        }
        if let mode = collection.windowSnappingActivationMode, mode != old.windowSnappingActivationMode {
            collection.activateWindows(with: mode)
        }
        return collection
    }

    /// Limits the app's own controls keep to, which the saved form doesn't.
    private static func check(_ collection: RuleCollection) throws {
        func key(_ value: String?, _ path: String) throws {
            guard let value, !choices(for: path, in: collection).contains(value), !value.hasPrefix("("),
                  !CustomRuleValidator.isValidKeyOrModified(value) else { return }
            throw Problem(message: refusal(of: [(path, friendlyNames[path] ?? path, value)], for: collection))
        }
        func homeRow(_ keys: some Sequence<String>, _ name: String) throws {
            guard let stray = keys.first(where: { !homeRowKeys.contains($0) }) else { return }
            throw Problem(message: "“\(name)” is for home row keys (\(HomeRowModsConfig.allKeys.joined(separator: " "))), not “\(stray)”.")
        }
        func limit(_ value: Int?, _ range: ClosedRange<Int>, _ name: String) throws {
            guard let value, !range.contains(value) else { return }
            throw Problem(message: "“\(name)” must be between \(range.lowerBound) and \(range.upperBound), not \(value).")
        }
        switch collection.configuration {
        case let .singleKeyPicker(config):
            try key(config.selectedOutput, "selectedOutput")
        case let .tapHoldPicker(config):
            try key(config.selectedTapOutput, "selectedTapOutput")
            try key(config.selectedHoldOutput, "selectedHoldOutput")
            try limit(config.capsWord?.timeoutMs, CapsWordOptions.timeoutRangeMs, "capsWord.timeoutMs")
        case let .sequences(config):
            try limit(config.globalTimeout, SequencesConfig.minimumPauseLimitMs ... SequencesConfig.maximumPauseLimitMs, "globalTimeout")
        case let .homeRowMods(config):
            try homeRow(config.enabledKeys, "enabledKeys")
            try homeRow(config.modifierAssignments.keys, "modifierAssignments")
            try homeRow(config.layerAssignments.keys, "layerAssignments")
            for modifier in config.modifierAssignments.values {
                try key(modifier, "modifierAssignments")
            }
            try limit(config.timing.holdDelay, 1 ... 2000, "timing.holdDelay")
            try limit(config.timing.tapWindow, 1 ... 2000, "timing.tapWindow")
        case let .homeRowLayerToggles(config):
            try homeRow(config.enabledKeys, "enabledKeys")
            try homeRow(config.layerAssignments.keys, "layerAssignments")
            try limit(config.timing.holdDelay, 1 ... 2000, "timing.holdDelay")
            try limit(config.timing.tapWindow, 1 ... 2000, "timing.tapWindow")
        case let .autoShiftSymbols(config):
            try limit(config.timeoutMs, 1 ... 2000, "timeoutMs")
        case let .keyRepeatControl(config):
            try limit(config.globalDelayMs, 1 ... 5000, "globalDelayMs")
            try limit(config.globalIntervalMs, 1 ... 5000, "globalIntervalMs")
        case let .layerPresetPicker(config):
            guard let chosen = config.selectedPresetId, !config.presets.contains(where: { $0.id == chosen }) else { break }
            throw Problem(message: refusal(of: [("selectedPresetId", "preset", chosen)], for: collection))
        case .list, .table, .chordGroups, .launcherGrid:
            break
        }
    }

    private static let homeRowKeys = Set(HomeRowModsConfig.allKeys + HomeRowModsConfig.vallackTopRowKeys)

    // MARK: - Names and values

    private static func savedName(_ name: String) -> String {
        if name == "holdTimeout" { return "timing.holdDelay" }
        return friendlyNames.first { $0.value == name }?.key ?? name
    }

    private static func choices(for path: String, in collection: RuleCollection) -> [String] {
        switch (path, collection.configuration) {
        case let ("selectedOutput", .singleKeyPicker(config)): config.presetOptions.map(\.output)
        case let ("selectedTapOutput", .tapHoldPicker(config)): config.tapOptions.map(\.output)
        case let ("selectedHoldOutput", .tapHoldPicker(config)): config.holdOptions.map(\.output)
        case let ("selectedPresetId", .layerPresetPicker(config)): config.presets.map(\.id)
        default: fixedChoices[path] ?? []
        }
    }

    private static func leaves(_ form: [String: Any], under prefix: String = "") -> [(String, Any)] {
        form.flatMap { key, value -> [(String, Any)] in
            guard !notOptions.contains(key) else { return [] }
            let path = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let group = value as? [String: Any], ["timing", "capsWord"].contains(key) { return leaves(group, under: path) }
            return [(path, value)]
        }
    }

    private static func value(at path: String, in form: [String: Any]) -> Any? {
        path.split(separator: ".").reduce(form as Any?) { ($0 as? [String: Any])?[String($1)] }
    }

    private static func set(_ value: Any, at path: String, in form: inout [String: Any]) {
        guard let dot = path.firstIndex(of: ".") else { form[path] = value; return }
        let head = String(path[..<dot])
        var group = form[head] as? [String: Any] ?? [:]
        set(value, at: String(path[path.index(after: dot)...]), in: &group)
        form[head] = group
    }

    private static func parse(_ text: String, like current: Any?, name: String) throws -> Any {
        if let number = current as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            switch text.lowercased() {
            case "true", "on", "yes": return true
            case "false", "off", "no": return false
            default: throw Problem(message: "“\(name)” is on or off, not “\(text)”.")
            }
        }
        if current is NSNumber {
            guard let number = Int(text) else { throw Problem(message: "“\(name)” is a whole number, not “\(text)”.") }
            return number
        }
        if current is [Any] || current is [String: Any] {
            if let data = text.data(using: .utf8), text.hasPrefix("[") || text.hasPrefix("{") {
                guard let parsed = try? JSONSerialization.jsonObject(with: data), (parsed is [Any]) == (current is [Any]) else {
                    throw Problem(message: "“\(name)” isn't valid JSON of the kind `pack options` shows.")
                }
                return identified(parsed)
            }
            guard current is [Any] else { throw Problem(message: "“\(name)” takes JSON, or set one entry with \(name).<key>=<value>.") }
            return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        // A new entry in a list of keys: a number where numbers are kept.
        if current == nil, let number = Int(text) { return number }
        return text
    }

    /// Items written by hand don't need an ID.
    private static func identified(_ value: Any) -> Any {
        if let list = value as? [Any] {
            return list.map { item -> Any in
                guard var entry = item as? [String: Any] else { return item }
                for (key, inner) in entry where inner is [Any] {
                    entry[key] = identified(inner)
                }
                if entry["id"] == nil { entry["id"] = UUID().uuidString }
                return entry
            }
        }
        return value
    }

    private static func text(_ value: Any) -> String {
        if let list = value as? [Any], list.isEmpty { return "[]" }
        if let words = value as? [String] { return words.sorted().joined(separator: ",") }
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
        if value is [Any] || value is [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        {
            return String(decoding: data, as: UTF8.self)
        }
        return "\(value)"
    }

    /// Lists of keys have no order; lists of items may gain fields when read.
    private static func same(_ now: Any, _ wanted: Any) -> Bool {
        if let now = now as? [String], let wanted = wanted as? [String] { return Set(now) == Set(wanted) }
        if let now = now as? [Any], let wanted = wanted as? [Any] { return now.count == wanted.count }
        return text(now) == text(wanted)
    }

    private static func refusal(of items: [(path: String, name: String, value: Any)], for collection: RuleCollection) -> String {
        items.map { item in
            let choices = choices(for: item.path, in: collection)
            let given = item.value is [Any] || item.value is [String: Any] ? "that value" : "“\(text(item.value))”"
            return "“\(item.name)” can't be \(given)." + (choices.isEmpty ? "" : " Choose one of: \(choices.joined(separator: ", ")).")
        }
        .joined(separator: " ")
    }
}
