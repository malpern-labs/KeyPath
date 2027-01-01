import KeyPathCore
import KeyPathRulesCore
import SwiftUI

/// Sheet for importing Karabiner-Elements configurations into KeyPath rule collections.
struct KarabinerImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(KanataViewModel.self) var kanataManager
    @Environment(\.services) private var services

    @State private var importSource: ImportSource = .autoDetect
    @State private var selectedFileURL: URL?
    @State private var pastedJSON: String = ""

    @State private var selection = KarabinerProfileSelection()

    @State private var conversionResult: KarabinerConversionResult?
    @State private var selectedCollectionIds: Set<UUID> = []
    @State private var selectedAppKeymapIds: Set<UUID> = []
    @State private var selectedLauncherIds: Set<UUID> = []

    @State private var isLoading = false
    @State private var isImporting = false
    @State private var errorMessage: String?
    @State private var showFilePicker = false
    @State private var showSkippedRules = false
    @State private var skippedRulesHeight: CGFloat = 320
    @State private var pasteDebounceTask: Task<Void, Never>?

    private let converterService = KarabinerConverterService()

    enum ImportSource: String, CaseIterable {
        case autoDetect = "Auto-Detect"
        case file = "Choose File"
        case paste = "Paste JSON"

        var title: String {
            switch self {
            case .autoDetect: String(localized: "Auto-Detect")
            case .file: String(localized: "Choose File")
            case .paste: String(localized: "Paste JSON")
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if conversionResult == nil {
                        sourceSelectionView
                    } else {
                        resultsPreview
                    }
                }
                .padding()
            }
            if let error = errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(error)
                        .foregroundStyle(.red)
                        .font(.caption)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.1))
                .clipShape(.rect(cornerRadius: 8))
                .padding(.horizontal)
            }

            Divider()
            footer
        }
        .disabled(isImporting)
        .frame(width: 560, height: 620)
        .onAppear { loadProfiles(source: importSource) }
        .onDisappear { pasteDebounceTask?.cancel() }
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                selectedFileURL = urls.first
                resetProfiles()
                loadProfiles(source: .file)
            case let .failure(error):
                errorMessage = String(localized: "Failed to select file: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Text("Import from Karabiner")
                .font(.title2)
                .fontWeight(.semibold)
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("karabiner-import-cancel")
        }
        .padding()
    }

    // MARK: - Source Selection

    private var sourceSelectionView: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Source picker
            Picker("Import Source", selection: $importSource) {
                ForEach(ImportSource.allCases, id: \.self) { source in
                    Text(source.title).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("karabiner-import-source-picker")
            .onChange(of: importSource) { _, _ in
                resetProfiles()
                loadProfiles(source: importSource)
            }

            switch importSource {
            case .autoDetect:
                autoDetectView
            case .file:
                filePickerView
            case .paste:
                pasteView
            }

            // Profile selection
            if !selection.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Profile")
                        .font(.headline)
                    Picker("Profile", selection: $selection.index) {
                        ForEach(selection.profiles, id: \.index) { profile in
                            HStack {
                                Text(profile.name)
                                if profile.isSelected {
                                    Text("(active)")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tag(profile.index as Int?)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }

            // Convert button
            Button {
                Task { await runConversion() }
            } label: {
                HStack {
                    if isLoading {
                        ProgressView()
                            .scaleEffect(0.8)
                    }
                    Text(isLoading ? "Converting..." : "Convert")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isLoading || !canConvert)
            .accessibilityIdentifier("karabiner-import-convert")
        }
    }

    private var autoDetectView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Karabiner Configuration")
                .font(.headline)

            if WizardSystemPaths.karabinerConfigExists {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading) {
                        Text("Configuration found")
                            .fontWeight(.medium)
                        Text(WizardSystemPaths.karabinerConfigPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.1))
                .clipShape(.rect(cornerRadius: 8))
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text("No Karabiner configuration found at default location")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1))
                .clipShape(.rect(cornerRadius: 8))

                Text("Try choosing a file or pasting JSON instead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var filePickerView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Karabiner JSON File")
                .font(.headline)
            if let fileURL = selectedFileURL {
                HStack {
                    Image(systemName: "doc.fill")
                        .foregroundStyle(.secondary)
                    Text(fileURL.lastPathComponent)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Change") { showFilePicker = true }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.1))
                .clipShape(.rect(cornerRadius: 8))
            } else {
                Button("Choose File") { showFilePicker = true }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("karabiner-import-file-button")
            }
        }
    }

    private var pasteView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paste JSON")
                .font(.headline)
            TextEditor(text: $pastedJSON)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 120)
                .border(Color.secondary.opacity(0.3))
                .clipShape(.rect(cornerRadius: 4))
                .accessibilityIdentifier("karabiner-import-paste-field")
                .onChange(of: pastedJSON) { _, newValue in
                    resetProfiles()
                    guard !newValue.isEmpty else { return }
                    pasteDebounceTask = Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled, importSource == .paste, pastedJSON == newValue else { return }
                        loadProfiles(source: .paste)
                    }
                }
            Text("Paste the contents of your karabiner.json file")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Results Preview

    private var resultsPreview: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let result = conversionResult {
                // Summary
                summaryBanner(result)

                // Collections
                if !result.collections.isEmpty {
                    let kept = keptMappingCounts(result)
                    sectionHeader(String(localized: "Rule Collections"), count: result.collections.count)
                    ForEach(result.collections) { collection in
                        let ticked = selectedCollectionIds.contains(collection.id)
                        let keptCount = kept[collection.id] ?? 0
                        checkboxRow(
                            title: collection.name,
                            subtitle: collectionSubtitle(total: collection.mappings.count, ticked: ticked, kept: keptCount),
                            icon: collection.icon ?? "keyboard",
                            // A ticked key whose layer is unticked would not be imported; show it that way.
                            isSelected: ticked && keptCount > 0,
                            accessibilityIdentifier: "karabiner-import-collection-\(collection.id.uuidString.lowercased())"
                        ) {
                            toggleSelection(collection.id, in: &selectedCollectionIds)
                        }
                    }
                }

                // App Keymaps
                if !result.appKeymaps.isEmpty {
                    sectionHeader(String(localized: "App-Specific Rules"), count: result.appKeymaps.count)
                    ForEach(result.appKeymaps) { keymap in
                        checkboxRow(
                            title: keymap.mapping.displayName,
                            subtitle: keymap.overrides.count == 1
                                ? String(localized: "1 override")
                                : String(localized: "\(keymap.overrides.count) overrides"),
                            icon: "app.badge",
                            isSelected: selectedAppKeymapIds.contains(keymap.id),
                            accessibilityIdentifier: "karabiner-import-app-keymap-\(keymap.id.uuidString.lowercased())"
                        ) {
                            toggleSelection(keymap.id, in: &selectedAppKeymapIds)
                        }
                    }
                }

                // Launcher Mappings
                if !result.launcherMappings.isEmpty {
                    sectionHeader(String(localized: "Launcher Shortcuts"), count: result.launcherMappings.count)
                    ForEach(result.launcherMappings) { mapping in
                        checkboxRow(
                            title: mapping.action.importReviewDescription,
                            subtitle: String(localized: "Key: \(mapping.key)"),
                            icon: "arrow.up.forward.app",
                            isSelected: selectedLauncherIds.contains(mapping.id),
                            accessibilityIdentifier: "karabiner-import-launcher-\(mapping.id.uuidString.lowercased())"
                        ) {
                            toggleSelection(mapping.id, in: &selectedLauncherIds)
                        }
                    }
                }

                // Warnings
                ForEach(result.warnings, id: \.self) { warning in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.blue)
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if conversionResult != nil {
                Button("Back") {
                    errorMessage = nil
                    conversionResult = nil
                }
                .accessibilityIdentifier("karabiner-import-back")
            }
            Spacer()
            if conversionResult != nil {
                let totalSelected = (conversionResult.map { keptMappingCounts($0).count } ?? 0)
                    + selectedAppKeymapIds.count + selectedLauncherIds.count
                Button("Import \(totalSelected) Items") {
                    Task { await performImport() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(totalSelected == 0)
                .accessibilityIdentifier("karabiner-import-button")
            }
        }
        .padding()
    }

    // MARK: - Helper Views

    private func summaryBanner(_ result: KarabinerConversionResult) -> some View {
        let converted = result.collections.count + result.appKeymaps.count + result.launcherMappings.count
        return HStack(spacing: 8) {
            Image(systemName: converted > 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(converted > 0 ? .green : .orange)
            VStack(alignment: .leading) {
                Text("Profile: \(result.profileName)")
                    .fontWeight(.medium)
                Text("\(converted) converted, \(result.skippedRules.count) skipped")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !result.skippedRules.isEmpty {
                Spacer(minLength: 0)
                Button("Skipped Rules") { showSkippedRules = true }
                    .settingsAction()
                    .accessibilityIdentifier("karabiner-import-skipped-rules")
                    .accessibilityValue(Text("\(result.skippedRules.count) skipped rules"))
                    .popover(isPresented: $showSkippedRules) {
                        skippedRulesDetails(result)
                    }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(converted > 0 ? Color.green.opacity(0.1) : Color.orange.opacity(0.1))
        .clipShape(.rect(cornerRadius: 8))
    }

    /// Keep the review visible and its selections intact while inspecting skipped rules.
    private func skippedRulesDetails(_ result: KarabinerConversionResult) -> some View {
        VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
            Text("\(result.skippedRules.count) skipped rules")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
                    ForEach(result.skippedRules) { skipped in
                        VStack(alignment: .leading, spacing: SettingsDesign.labelGap) {
                            Text(skipped.description).fontWeight(.medium)
                            Text(skipped.reason).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { min(320, ceil($0.size.height)) } action: {
                    skippedRulesHeight = $0
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: skippedRulesHeight)
            HStack {
                Spacer()
                Button("Done") { showSkippedRules = false }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("karabiner-import-skipped-rules-done")
            }
        }
        .padding(SettingsDesign.cardInset)
        .frame(width: 420)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.headline)
            Spacer()
            Text("\(count)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15))
                .clipShape(.capsule)
        }
    }

    private func checkboxRow(
        title: String,
        subtitle: String,
        icon: String,
        isSelected: Bool,
        accessibilityIdentifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? .blue : .secondary)
                Image(systemName: icon)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline)
                        .fontWeight(.medium)
                        // A launcher row shows its full URL or script path; keep long ones tidy.
                        .lineLimit(3)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    /// Mappings each ticked collection would import, by collection. A collection
    /// that would import nothing (its layer is unticked) is absent.
    private func keptMappingCounts(_ result: KarabinerConversionResult) -> [UUID: Int] {
        let kept = KarabinerConverterService.collectionsToImport(from: result.collections, selected: selectedCollectionIds)
        return Dictionary(kept.map { ($0.id, $0.mappings.count) }, uniquingKeysWith: { first, _ in first })
    }

    private func collectionSubtitle(total: Int, ticked: Bool, kept: Int) -> String {
        if ticked, kept == 0 {
            return String(localized: "Not imported: this key turns on a layer you left out")
        }
        if ticked, kept < total {
            return String(localized: "\(kept) of \(total) mappings. The rest turn on a layer you left out")
        }
        return total == 1 ? String(localized: "1 mapping") : String(localized: "\(total) mappings")
    }

    private func toggleSelection(_ id: UUID, in set: inout Set<UUID>) {
        if set.contains(id) {
            set.remove(id)
        } else {
            set.insert(id)
        }
    }

    // MARK: - Computed Properties

    private var canConvert: Bool {
        switch importSource {
        case .autoDetect:
            WizardSystemPaths.karabinerConfigExists
        case .file:
            selectedFileURL != nil
        case .paste:
            !pastedJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    // MARK: - Data Loading

    private func resetProfiles() {
        pasteDebounceTask?.cancel()
        selection = KarabinerProfileSelection()
        errorMessage = nil
    }

    private func loadProfiles(source: ImportSource) {
        guard source == importSource, let data = loadData(source: source), !data.isEmpty else { return }
        do {
            _ = try selection.refresh(data)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadData(source: ImportSource) -> Data? {
        switch source {
        case .autoDetect:
            let path = WizardSystemPaths.karabinerConfigPath
            return Foundation.FileManager().contents(atPath: path)
        case .file:
            guard let url = selectedFileURL else { return nil }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            return try? Data(contentsOf: url)
        case .paste:
            return pastedJSON.data(using: .utf8)
        }
    }

    // MARK: - Conversion

    private func runConversion() async {
        pasteDebounceTask?.cancel()
        isLoading = true
        errorMessage = nil

        guard let data = loadData(source: importSource) else {
            resetProfiles()
            errorMessage = String(localized: "Could not load configuration data")
            isLoading = false
            return
        }

        do {
            if try selection.refresh(data) {
                errorMessage = String(localized: "Review the profile for this configuration, then click Convert again.")
                isLoading = false
                return
            }
            let result = try converterService.convert(data: data, profileIndex: selection.index)
            conversionResult = result

            // Select all by default
            selectedCollectionIds = Set(result.collections.map(\.id))
            selectedAppKeymapIds = Set(result.appKeymaps.map(\.id))
            selectedLauncherIds = Set(result.launcherMappings.map(\.id))
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    // MARK: - Import

    private func performImport() async {
        guard !isImporting, let result = conversionResult else { return }
        isImporting = true
        defer { isImporting = false }
        errorMessage = nil

        // Resolve app conflicts inside the save transaction before writing other selections.
        let appKeymaps = result.appKeymaps.filter { selectedAppKeymapIds.contains($0.id) }
        if !appKeymaps.isEmpty {
            do {
                try await kanataManager.underlyingManager.mutateAppKeymaps(store: services.appKeymapStore) { current in
                    try AppKeymapStore.importKarabinerKeymaps(appKeymaps, into: &current)
                }
            } catch {
                errorMessage = String(localized: "App keymaps: \(error.localizedDescription)")
                return
            }
        }

        var errors: [String] = []
        for collection in KarabinerConverterService.collectionsToImport(from: result.collections, selected: selectedCollectionIds) {
            if await !(kanataManager.addRuleCollection(collection)) {
                errors.append(String(localized: "Collection '\(collection.name)' was not imported."))
            }
        }

        // Import selected launcher mappings into the launcher collection
        let selectedLaunchers = result.launcherMappings.filter { selectedLauncherIds.contains($0.id) }
        let imported = await kanataManager.underlyingManager.ruleCollectionsManager.importLaunchers(selectedLaunchers)
        if !imported.saved { errors.append(String(localized: "Launcher mappings were not imported.")) }

        if !errors.isEmpty {
            let failures = String(localized: "Some items failed to import: \(errors.joined(separator: "; "))")
            errorMessage = [failures, imported.notice].compactMap(\.self).joined(separator: "\n\n")
        } else {
            if let notice = imported.notice { kanataManager.underlyingManager.onWarning?(notice) }
            dismiss()
        }
    }
}

/// A profile index is meaningful only for the exact input shown in the picker.
struct KarabinerProfileSelection {
    private var input: Data?
    private(set) var profiles: [(name: String, index: Int, isSelected: Bool)] = []
    var index: Int?

    /// Returns true when conversion must wait for a fresh profile review.
    mutating func refresh(_ data: Data) throws -> Bool {
        guard data != input else { return false }
        let replacingInput = input != nil
        self = Self()
        profiles = try KarabinerConverterService().getProfiles(from: data)
        input = data
        index = profiles.first(where: { $0.isSelected })?.index ?? profiles.first?.index
        return replacingInput || profiles.count > 1
    }
}
