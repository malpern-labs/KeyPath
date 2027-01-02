import KeyPathRulesCore
import SwiftUI

/// Sheet for importing QMK keyboard layouts from URL or file
struct QMKImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedLayoutId: String
    var onImportComplete: (() -> Void)?

    @State private var model = QMKImport()
    @State private var showFilePicker = false

    var body: some View {
        VStack(spacing: 20) {
            // Header
            HStack {
                Text("Import QMK Layout")
                    .font(.title2)
                    .fontWeight(.semibold)
                Spacer()
                Button("Cancel") {
                    model.cancel()
                    dismiss()
                }
                .accessibilityIdentifier("qmk-import-cancel-button")
            }
            .padding(.horizontal)
            .padding(.top)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Import method selection
                    Picker("Import Method", selection: $model.method) {
                        Text("From URL").tag(QMKImport.Method.url)
                        Text("From File").tag(QMKImport.Method.file)
                    }
                    .pickerStyle(.segmented)

                    // URL input
                    if model.method == .url {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("QMK info.json URL")
                                .font(.headline)
                            TextField("https://raw.githubusercontent.com/qmk/qmk_firmware/.../info.json", text: $model.urlString)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("qmk-import-url-field")
                            Text("Paste a GitHub raw URL to a QMK keyboard's info.json file")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // File picker
                    if model.method == .file {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("QMK info.json File")
                                .font(.headline)
                            if let fileURL = model.fileURL {
                                HStack {
                                    Text(fileURL.lastPathComponent)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Change") {
                                        showFilePicker = true
                                    }
                                }
                                .padding()
                                .background(Color.secondary.opacity(0.1))
                                .clipShape(.rect(cornerRadius: 8))
                            } else {
                                Button("Choose File") {
                                    showFilePicker = true
                                }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("qmk-import-file-button")
                            }
                            Text("Select a QMK keyboard's info.json file from your computer")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Key mapping type
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Keyboard Type")
                            .font(.headline)
                        Picker("Keyboard Type", selection: $model.keyMappingType) {
                            Text("ANSI (US)").tag(KeyMappingType.ansi)
                            Text("ISO (Intl)").tag(KeyMappingType.iso)
                            Text("JIS (JP)").tag(KeyMappingType.jis)
                        }
                        .pickerStyle(.segmented)
                        Text("Select ANSI for US keyboards, ISO for European/International, JIS for Japanese keyboards")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Layout variant selection (shown after loading)
                    if !model.availableVariants.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Layout Variant")
                                .font(.headline)
                            Picker("Layout Variant", selection: $model.selectedVariant) {
                                Text("Default").tag(nil as String?)
                                ForEach(model.availableVariants, id: \.self) { variant in
                                    Text(variant.capitalized).tag(variant as String?)
                                }
                            }
                            .pickerStyle(.menu)
                            Text("Some keyboards have multiple layout variants (ANSI, ISO, JIS, etc.)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Layout name
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Layout Name")
                            .font(.headline)
                        TextField("My Custom Keyboard", text: $model.layoutName)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("qmk-import-name-field")
                        Text("Give this layout a name for easy identification")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Warning message (non-fatal)
                    if let warning = model.warningMessage {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(warning)
                                .foregroundStyle(.orange)
                                .font(.caption)
                        }
                        .padding()
                        .background(Color.orange.opacity(0.1))
                        .clipShape(.rect(cornerRadius: 8))
                    }

                    // Error message
                    if let error = model.errorMessage {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(error)
                                .foregroundStyle(.red)
                                .font(.caption)
                        }
                        .padding()
                        .background(Color.red.opacity(0.1))
                        .clipShape(.rect(cornerRadius: 8))
                    }

                    // Import button
                    Button {
                        model.run { layoutID, isComplete in
                            selectedLayoutId = layoutID
                            onImportComplete?()
                            if isComplete { dismiss() }
                        }
                    } label: {
                        HStack {
                            if model.isLoading {
                                ProgressView()
                                    .scaleEffect(0.8)
                            }
                            Text(model.isLoading ? "Importing..." : "Import Layout")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isLoading || !model.canImport)
                    .accessibilityIdentifier("qmk-import-button")
                }
                .padding()
            }
        }
        .frame(width: 500, height: 600)
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first { model.fileURL = url }
            case let .failure(error):
                model.errorMessage = String(localized: "Failed to select file: \(error.localizedDescription)")
            }
        }
        .onDisappear { model.cancel() }
    }

    /// Extract QMK keyboard path from a GitHub URL.
    /// Handles patterns like:
    ///   github.com/qmk/qmk_firmware/.../keyboards/crkbd/rev1/...
    ///   raw.githubusercontent.com/qmk/qmk_firmware/.../keyboards/crkbd/rev1/info.json
    nonisolated static func extractKeyboardPath(from urlString: String) -> String? {
        guard let range = urlString.range(of: "keyboards/") else { return nil }
        let afterKeyboards = String(urlString[range.upperBound...])
        let components = afterKeyboards.components(separatedBy: "/")
        // Stop at "keymaps" folder or known terminal file extensions (.json, .c, .h, .md).
        // Don't stop on dots in general — QMK has keyboards with dotted versions like "jones/rev03.1".
        var pathComponents: [String] = []
        for component in components {
            if component == "keymaps" || component.hasSuffix(".json") || component.hasSuffix(".c") ||
                component.hasSuffix(".h") || component.hasSuffix(".md")
            {
                break
            }
            pathComponents.append(component)
        }
        let path = pathComponents.joined(separator: "/")
        return path.isEmpty ? nil : path
    }
}

#Preview {
    QMKImportSheet(selectedLayoutId: .constant("macbook-us"))
}
