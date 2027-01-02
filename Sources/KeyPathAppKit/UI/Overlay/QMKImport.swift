import Foundation
import KeyPathRulesCore
import Observation

/// One import in the sheet. What was fetched, its variants and the work under way belong to one
/// source: another source starts again, and Cancel ends it with nothing saved.
@MainActor
@Observable
final class QMKImport {
    enum Method {
        case url
        case file
    }

    /// Where the data, the key labels and the saved layouts come from and go.
    struct Access {
        var read: (URL) async throws -> Data = { try await QMKImportService.read($0) }
        var keymap: (String) async -> [String]? = Self.fetchKeymap
        var service = QMKImportService.shared

        private static func fetchKeymap(_ keyboardPath: String) async -> [String]? {
            await QMKKeyboardDatabase.shared.fetchDefaultKeymap(keyboardPath: keyboardPath)
        }
    }

    var method = Method.url {
        didSet { if method != oldValue { startAgain() } }
    }

    var urlString = "" {
        didSet { if urlString != oldValue { startAgain() } }
    }

    /// Choosing a file reads it again, even the same one.
    var fileURL: URL? {
        didSet { startAgain() }
    }

    var layoutName = ""
    var keyMappingType = KeyMappingType.ansi
    var selectedVariant: String? {
        didSet { followVariant() }
    }

    private(set) var availableVariants: [String] = []
    private(set) var isLoading = false
    private(set) var warningMessage: String?
    var errorMessage: String?

    private let access: Access
    private var data: Data?
    private var work: Task<Void, Never>?
    /// The keyboard type before a variant's name changed it.
    private var typeBeforeVariant: KeyMappingType?

    init(access: Access = Access()) {
        self.access = access
    }

    var canImport: Bool {
        source != nil && !layoutName.isEmpty
    }

    private var source: URL? {
        method == .url ? URL(string: urlString) : fileURL
    }

    /// Ends the import. A layout still being saved is taken out again.
    func cancel() {
        work?.cancel()
        isLoading = false
    }

    /// The first time shows the source's variants, to choose from. The next imports it.
    /// - Parameter onSaved: Gets the layout's ID, and whether there is nothing more to say about it.
    func run(onSaved: @escaping @MainActor (_ layoutID: String, _ isComplete: Bool) -> Void) {
        start { [self] source in
            let data = try await load(source)
            guard !availableVariants.isEmpty else {
                try showVariants(of: data)
                return
            }
            try await save(data, from: source, onSaved: onSaved)
        }
    }

    /// Waits for the work under way, if any.
    func finishWork() async {
        await work?.value
    }

    private func startAgain() {
        cancel()
        data = nil
        availableVariants = []
        selectedVariant = nil
        if let typeBeforeVariant { keyMappingType = typeBeforeVariant }
        typeBeforeVariant = nil
        errorMessage = nil
        warningMessage = method == .url ? Self.warning(aboutURL: urlString) : nil
        guard method == .file, fileURL != nil else { return }
        start { [self] source in
            do {
                try await showVariants(of: load(source))
            } catch {
                throw QMKImportError.unreadableVariants(error)
            }
        }
    }

    private func start(_ step: @escaping @MainActor (URL) async throws -> Void) {
        cancel()
        errorMessage = nil
        guard let source else { return }
        isLoading = true
        work = Task {
            do {
                try await step(source)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            if !Task.isCancelled { isLoading = false }
        }
    }

    private func load(_ source: URL) async throws -> Data {
        if let data { return data }
        if method == .url, source.isFileURL {
            throw QMKImportError.invalidURL(String(localized: "URL must use http or https protocol"))
        }
        let fetched = try await access.read(source)
        try Task.checkCancellation()
        data = fetched
        return fetched
    }

    private func showVariants(of data: Data) throws {
        availableVariants = try access.service.getAvailableVariants(from: data)
        selectedVariant = availableVariants.first
    }

    private func save(_ data: Data, from source: URL, onSaved: @MainActor (String, Bool) -> Void) async throws {
        warningMessage = nil
        let sourceURL = source.isFileURL ? nil : source.absoluteString
        let name = layoutName
        let variant = selectedVariant
        let layout = try await access.service.layout(from: data, sourceURL: sourceURL, keyMappingType: keyMappingType)
        try Task.checkCancellation()

        // The keymap gives better labels than the key positions do.
        let keyboardPath = sourceURL.flatMap(QMKImportSheet.extractKeyboardPath)
        var keymap: [String]?
        if let keyboardPath { keymap = await access.keymap(keyboardPath) }
        try Task.checkCancellation()

        let id = await access.service.saveCustomLayout(
            layout: layout, name: name, sourceURL: sourceURL, layoutJSON: data, layoutVariant: variant,
            defaultKeymap: keymap, keyboardPath: keyboardPath
        )
        if Task.isCancelled {
            await access.service.deleteCustomLayout(layoutId: String(id.dropFirst("custom-".count)))
            throw CancellationError()
        }

        let unmatched = layout.keys.filter { $0.label == "?" }.count
        let matched = layout.keys.isEmpty ? 0 : Double(layout.keys.count - unmatched) / Double(layout.keys.count)
        let percent = Int(matched * 100)
        if keymap == nil, keyboardPath != nil {
            warningMessage = String(localized: "Imported with limited key labels — keymap not available for this keyboard.")
        } else if matched < 0.5 {
            warningMessage = String(localized: "Poor import quality: only \(percent)% of keys matched. The layout may not be usable. Try a different keyboard type or layout variant.")
        } else if matched < 0.9 {
            warningMessage = String(localized: "Imported with \(percent)% key match. Some keys may not highlight correctly.")
        }
        onSaved(id, warningMessage == nil)
    }

    private func followVariant() {
        guard let variant = selectedVariant?.lowercased() else { return }
        let type: KeyMappingType? = if variant.contains("jis") || variant.contains("jp") {
            .jis
        } else if variant.contains("iso") {
            .iso
        } else if variant.contains("ansi") {
            .ansi
        } else {
            nil
        }
        guard let type else { return }
        if typeBeforeVariant == nil { typeBeforeVariant = keyMappingType }
        keyMappingType = type
    }

    private static func warning(aboutURL text: String) -> String? {
        guard !text.isEmpty else { return nil }
        guard let url = URL(string: text) else { return String(localized: "Invalid URL format") }
        guard url.scheme == "https" || url.scheme == "http" else {
            return String(localized: "URL must use http or https protocol")
        }
        guard !text.contains("raw.githubusercontent.com") else { return nil }
        return String(localized: "Warning: URL doesn't appear to be a GitHub raw URL. Import may fail if the URL doesn't point to valid QMK JSON.")
    }
}
