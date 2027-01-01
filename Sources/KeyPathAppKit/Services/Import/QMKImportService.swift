import Foundation
import KeyPathCore
import KeyPathRulesCore

private extension StoredLayout {
    var isQMKCatalogImport: Bool {
        guard let sourceURL else { return false }
        return URL(string: sourceURL)?.host?.lowercased() == "keyboards.qmk.fm"
    }
}

/// Service for importing QMK keyboard layouts from URLs or files
actor QMKImportService {
    static let shared = QMKImportService()
    private let userDefaults: UserDefaults
    private let usesStandardDefaults: Bool
    private let fetchFreshKeymap: @Sendable (String) async -> [String]?

    init(
        userDefaults: sending UserDefaults? = nil,
        fetchFreshKeymap: @escaping @Sendable (String) async -> [String]? = { keyboardPath in
            await QMKKeyboardDatabase.shared.refreshDefaultKeymap(keyboardPath: keyboardPath)
        }
    ) {
        usesStandardDefaults = userDefaults == nil
        self.userDefaults = userDefaults ?? .standard
        self.fetchFreshKeymap = fetchFreshKeymap
    }

    private func invalidateLayoutCache() {
        // PhysicalLayout caches only the standard defaults store.
        if usesStandardDefaults { PhysicalLayout.invalidateCustomLayoutCache() }
    }

    enum ImportQuality: Equatable {
        case high, limitedLabels
        case partial(percent: Int), unusable(percent: Int)
    }

    func importKeyboard(
        _ keyboard: KeyboardMetadata,
        fetchData: @Sendable (KeyboardMetadata) async throws -> Data = { try await QMKKeyboardDatabase.shared.fetchKeyboardData($0) },
        fetchKeymap: @Sendable (String) async -> [String]? = { await QMKKeyboardDatabase.shared.fetchDefaultKeymap(keyboardPath: $0) }
    ) async throws -> (layoutID: String, quality: ImportQuality) {
        let data = try await fetchData(keyboard)
        let info = try JSONDecoder().decode(QMKLayoutParser.QMKKeyboardInfo.self, from: data)
        guard !info.layouts.isEmpty else {
            throw QMKImportError.noLayoutFound(String(localized: "No layout definitions found for '\(keyboard.name)'"))
        }

        let id = "custom-\(UUID().uuidString)"
        let result: QMKLayoutParser.ParseResult
        let usedKeymap: [String]?
        if let tokens = await fetchKeymap(keyboard.id),
           let parsed = QMKLayoutParser.parseWithKeymap(data: data, keymapTokens: tokens, idOverride: id, nameOverride: keyboard.name)
        {
            result = parsed
            usedKeymap = tokens
        } else if let parsed = QMKLayoutParser.parseByPositionWithQuality(data: data, idOverride: id, nameOverride: keyboard.name) {
            result = parsed
            usedKeymap = nil
        } else {
            throw QMKImportError.parseError(String(localized: "Failed to parse layout for '\(keyboard.name)'"))
        }

        saveCustomLayout(
            layout: result.layout,
            name: keyboard.manufacturer.map { String(localized: "\(keyboard.name) by \($0)") } ?? keyboard.name,
            sourceURL: keyboard.infoJsonURL?.absoluteString, layoutJSON: data, layoutVariant: nil,
            defaultKeymap: usedKeymap, keyboardPath: keyboard.id, replacingQMKImport: true
        )
        let percent = Int(result.matchRatio * 100)
        let quality: ImportQuality = if !result.isUsable {
            .unusable(percent: percent)
        } else if usedKeymap == nil {
            .limitedLabels
        } else if !result.isHighQuality {
            .partial(percent: percent)
        } else {
            .high
        }
        return (result.layout.id, quality)
    }

    /// Import a QMK layout from a URL
    /// - Parameters:
    ///   - url: URL to the QMK info.json file (typically GitHub raw URL)
    ///   - layoutVariant: Optional layout variant name (e.g., "ansi", "iso"). If nil, uses "default_transform" or first available
    ///   - keyMappingType: Type of keycode mapping to use (ansi or iso)
    /// - Returns: Parsed PhysicalLayout
    /// - Throws: QMKImportError
    func importFromURL(_ url: URL, layoutVariant: String? = nil, keyMappingType: KeyMappingType = .ansi) async throws -> PhysicalLayout {
        // Validate URL
        guard url.scheme == "https" || url.scheme == "http" else {
            throw QMKImportError.invalidURL("URL must use http or https protocol")
        }

        // Fetch JSON data
        let (data, response) = try await URLSession.shared.data(from: url)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw QMKImportError.networkError("Invalid response type")
        }

        guard (200 ... 299).contains(httpResponse.statusCode) else {
            throw QMKImportError.networkError("HTTP \(httpResponse.statusCode): \(HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode))")
        }

        // Check response size (10MB limit)
        if data.count > 10 * 1024 * 1024 {
            throw QMKImportError.invalidJSON(String(localized: "Response too large (max 10MB). Size: \(data.count / 1024 / 1024)MB"))
        }

        return try parseQMKData(data, sourceURL: url.absoluteString, layoutVariant: layoutVariant, keyMappingType: keyMappingType)
    }

    /// Import a QMK layout from a local file
    /// - Parameters:
    ///   - fileURL: Local file URL to the QMK info.json file
    ///   - layoutVariant: Optional layout variant name
    ///   - keyMappingType: Type of keycode mapping to use
    /// - Returns: Parsed PhysicalLayout
    /// - Throws: QMKImportError
    func importFromFile(_ fileURL: URL, layoutVariant: String? = nil, keyMappingType: KeyMappingType = .ansi) async throws -> PhysicalLayout {
        guard fileURL.isFileURL else {
            throw QMKImportError.invalidURL("File URL must be a local file path")
        }

        // Check file size before reading (10MB limit)
        let fileAttributes = try Foundation.FileManager().attributesOfItem(atPath: fileURL.path)
        if let fileSize = fileAttributes[.size] as? Int64, fileSize > 10 * 1024 * 1024 {
            throw QMKImportError.invalidJSON(String(localized: "File too large (max 10MB). File size: \(fileSize / 1024 / 1024)MB"))
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw QMKImportError.invalidURL("Failed to read file: \(error.localizedDescription)")
        }

        // Double-check data size (in case attributes check failed)
        if data.count > 10 * 1024 * 1024 {
            throw QMKImportError.invalidJSON(String(localized: "File too large (max 10MB). File size: \(data.count / 1024 / 1024)MB"))
        }

        return try parseQMKData(data, sourceURL: nil, layoutVariant: layoutVariant, keyMappingType: keyMappingType)
    }

    /// Parse QMK JSON data and convert to PhysicalLayout
    /// - Parameter idOverride: If nil, QMKLayoutParser will generate an ID from the JSON
    private func parseQMKData(_ data: Data, sourceURL: String?, layoutVariant _: String?, keyMappingType: KeyMappingType) throws -> PhysicalLayout {
        // Decode QMK keyboard info
        let info: QMKLayoutParser.QMKKeyboardInfo
        do {
            info = try JSONDecoder().decode(QMKLayoutParser.QMKKeyboardInfo.self, from: data)
        } catch {
            throw QMKImportError.invalidJSON("Failed to parse JSON: \(error.localizedDescription)")
        }

        guard !info.layouts.isEmpty else {
            throw QMKImportError.noLayoutFound(String(localized: "No layout definitions found in JSON"))
        }

        // Choose keycode mapping function based on type
        let keyMapping: (Int, Int) -> (keyCode: UInt16, label: String)? = switch keyMappingType {
        case .ansi:
            ANSIPositionTable.keyMapping(row:col:)
        case .iso:
            ISOPositionTable.keyMapping(row:col:)
        case .jis:
            JISPositionTable.keyMapping(row:col:)
        }

        // Generate ID only for new imports (when sourceURL is provided)
        // For reloads from storage, pass nil and let the caller set the ID
        let idOverride: String? = if sourceURL != nil {
            "custom-\(UUID().uuidString)"
        } else {
            nil // Will use JSON's ID or generate in QMKLayoutParser
        }

        // Use a safe name: fall back to "Imported Keyboard" if name is empty
        let safeName = info.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? String(localized: "Imported Keyboard")
            : info.name

        // Parse layout using QMKLayoutParser
        guard let layout = QMKLayoutParser.parse(
            data: data,
            keyMapping: keyMapping,
            idOverride: idOverride,
            nameOverride: safeName
        ) else {
            throw QMKImportError.parseError(String(localized: "Failed to parse layout from JSON. The layout may have 0 valid keys."))
        }

        return layout
    }

    /// Save a custom layout to persistent storage
    /// - Parameters:
    ///   - layout: The PhysicalLayout to save
    ///   - name: User-provided name for the layout (will be made unique if duplicate)
    ///   - sourceURL: Original import URL (if any)
    ///   - layoutJSON: Raw JSON data used to create the layout
    ///   - layoutVariant: Selected layout variant name
    ///   - keyboardPath: QMK keyboard path for re-fetching keymap
    /// - Returns: The ID it is found by, which a file's own ID is not.
    @discardableResult
    func saveCustomLayout(
        layout: PhysicalLayout,
        name: String,
        sourceURL: String?,
        layoutJSON: Data,
        layoutVariant: String?,
        defaultKeymap: [String]? = nil,
        keyboardPath: String? = nil,
        replacingQMKImport: Bool = false
    ) -> String {
        var store = CustomLayoutStore.load(from: userDefaults)
        if replacingQMKImport { store.layouts.removeAll(where: \.isQMKCatalogImport) }

        // Ensure unique name
        let existingNames = Set(store.layouts.map(\.name))
        var uniqueName = name
        if existingNames.contains(uniqueName) {
            var counter = 2
            while existingNames.contains(uniqueName) {
                uniqueName = "\(name) (\(counter))"
                counter += 1
            }
        }

        // Use layout's ID if it starts with "custom-", otherwise generate new UUID
        let layoutId = layout.id.hasPrefix("custom-") ? String(layout.id.dropFirst(7)) : UUID().uuidString

        let storedLayout = StoredLayout(
            id: layoutId,
            name: uniqueName,
            sourceURL: sourceURL,
            layoutJSON: layoutJSON,
            layoutVariant: layoutVariant,
            defaultKeymap: defaultKeymap,
            keyboardPath: keyboardPath
        )

        store.layouts.append(storedLayout)
        store.save(to: userDefaults)

        invalidateLayoutCache()
        return "custom-\(layoutId)"
    }

    /// Check if a stored layout has a keyboard path (needed for keymap re-fetch).
    func hasKeyboardPath(layoutId: String) -> Bool {
        let store = CustomLayoutStore.load(from: userDefaults)
        return store.layouts.first { $0.id == layoutId }?.keyboardPath != nil
    }

    /// Result of a keymap refresh attempt
    enum KeymapRefreshResult {
        case success(tokenCount: Int)
        case failure(String)
    }

    /// Re-fetch the keymap for a stored layout and update it in place.
    func refreshKeymap(layoutId: String) async -> KeymapRefreshResult {
        var store = CustomLayoutStore.load(from: userDefaults)

        guard let index = store.layouts.firstIndex(where: { $0.id == layoutId }) else {
            return .failure(String(localized: "Layout not found"))
        }

        let storedLayout = store.layouts[index]

        guard let kbPath = storedLayout.keyboardPath else {
            return .failure(String(localized: "No keyboard path available for re-fetch"))
        }

        guard let keymapTokens = await fetchFreshKeymap(kbPath) else {
            return .failure(String(localized: "Could not fetch keymap — GitHub may be rate-limited or the keymap is unavailable for this keyboard"))
        }

        // Update the stored layout with the new keymap tokens
        let updated = StoredLayout(
            id: storedLayout.id,
            name: storedLayout.name,
            sourceURL: storedLayout.sourceURL,
            layoutJSON: storedLayout.layoutJSON,
            importDate: storedLayout.importDate,
            layoutVariant: storedLayout.layoutVariant,
            defaultKeymap: keymapTokens,
            keyboardPath: storedLayout.keyboardPath
        )

        store.layouts[index] = updated
        store.save(to: userDefaults)

        invalidateLayoutCache()

        return .success(tokenCount: keymapTokens.count)
    }

    /// Load all custom layouts from storage
    /// - Returns: Array of PhysicalLayout objects reconstructed from stored data
    func loadCustomLayouts() -> [PhysicalLayout] {
        var store = CustomLayoutStore.load(from: userDefaults)

        // Deduplicate QMK imports: keep only the most recent one
        let qmkImports = store.layouts.filter(\.isQMKCatalogImport)
        if qmkImports.count > 1 {
            let newest = qmkImports.max(by: { $0.importDate < $1.importDate })
            store.layouts.removeAll { stored in
                stored.isQMKCatalogImport && stored.id != newest?.id
            }
            store.save(to: userDefaults)
        }

        return store.layouts.compactMap { storedLayout in
            // Determine keycode mapping type from variant
            let keyMappingType: KeyMappingType = if let variant = storedLayout.layoutVariant?.lowercased() {
                if variant.contains("jis") || variant.contains("jp") {
                    .jis
                } else if variant.contains("iso") {
                    .iso
                } else {
                    .ansi
                }
            } else {
                .ansi
            }

            // Re-parse the layout from stored JSON, preserving the stored ID
            do {
                let layoutId = "custom-\(storedLayout.id)"

                // Strategy 1: Use cached keymap tokens (best quality)
                if let keymapTokens = storedLayout.defaultKeymap,
                   let result = QMKLayoutParser.parseWithKeymap(
                       data: storedLayout.layoutJSON,
                       keymapTokens: keymapTokens,
                       idOverride: layoutId,
                       nameOverride: storedLayout.name
                   )
                {
                    return result.layout
                }

                // Strategy 2: Position-based parsing (works regardless of matrix wiring)
                if let result = QMKLayoutParser.parseByPositionWithQuality(
                    data: storedLayout.layoutJSON,
                    idOverride: layoutId,
                    nameOverride: storedLayout.name
                ) {
                    return result.layout
                }

                // Strategy 3: Matrix-based parsing for bundled keyboards with known matrices
                let layout = try parseQMKData(
                    storedLayout.layoutJSON,
                    sourceURL: nil,
                    layoutVariant: storedLayout.layoutVariant,
                    keyMappingType: keyMappingType
                )
                return PhysicalLayout(
                    id: layoutId,
                    name: storedLayout.name,
                    keys: layout.keys
                )
            } catch {
                AppLogger.shared.warn("⚠️ [QMKImportService] Failed to reload custom layout '\(storedLayout.name)': \(error.localizedDescription)")
                return nil
            }
        }
    }

    /// Delete a custom layout
    /// - Parameter layoutId: ID of the layout to delete
    func deleteCustomLayout(layoutId: String) {
        var store = CustomLayoutStore.load(from: userDefaults)
        store.layouts.removeAll { $0.id == layoutId }
        store.save(to: userDefaults)

        invalidateLayoutCache()
    }

    /// Get available layout variants from a QMK JSON
    /// - Parameter data: QMK JSON data
    /// - Returns: Array of layout variant names
    /// - Throws: QMKImportError
    /// Note: This is a nonisolated method since it only reads data, no shared state
    nonisolated func getAvailableVariants(from data: Data) throws -> [String] {
        let info: QMKLayoutParser.QMKKeyboardInfo
        do {
            info = try JSONDecoder().decode(QMKLayoutParser.QMKKeyboardInfo.self, from: data)
        } catch {
            throw QMKImportError.invalidJSON("Failed to parse JSON: \(error.localizedDescription)")
        }
        return Array(info.layouts.keys).sorted()
    }
}

/// Type of keycode mapping to use when parsing QMK layouts
enum KeyMappingType {
    case ansi
    case iso
    case jis
}

/// Errors that can occur during QMK import
enum QMKImportError: LocalizedError {
    case invalidURL(String)
    case networkError(String)
    case invalidJSON(String)
    case noLayoutFound(String)
    case parseError(String)

    var errorDescription: String? {
        switch self {
        case let .invalidURL(message):
            String(localized: "Invalid URL: \(message)")
        case let .networkError(message):
            String(localized: "Network error: \(message)")
        case let .invalidJSON(message):
            String(localized: "Invalid JSON: \(message)")
        case let .noLayoutFound(message):
            String(localized: "No layout found: \(message)")
        case let .parseError(message):
            String(localized: "Parse error: \(message)")
        }
    }
}
