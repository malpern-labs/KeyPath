import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct OverlayExclusionsView: View {
    @Environment(\.services) private var services
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("KeyPath hides the keyboard overlay and layer list and mutes its sounds while these apps are active. Your mappings still work.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List(selection: $selection) {
                ForEach(services.preferences.overlaySuppressedBundleIDs.sorted(), id: \.self) { id in
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                        HStack {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable().frame(width: 18, height: 18)
                                .accessibilityHidden(true)
                            Text(verbatim: FileManager.default.displayName(atPath: url.path))
                        }
                        .help(id)
                    } else {
                        Text(verbatim: id)
                    }
                }
            }
            .frame(height: 164)
            .accessibilityLabel("Apps with hidden overlay")
            .accessibilityIdentifier("overlay-suppressed-apps")

            HStack(spacing: 4) {
                Button("Add Apps…", systemImage: "plus", action: addApps)
                    .accessibilityIdentifier("overlay-suppressed-add-app")
                Button("Remove App", systemImage: "minus") {
                    guard let selection else { return }
                    services.preferences.overlaySuppressedBundleIDs.remove(selection)
                    self.selection = nil
                }
                .disabled(selection.map { !services.preferences.overlaySuppressedBundleIDs.contains($0) } ?? true)
                .accessibilityIdentifier("overlay-suppressed-remove-app")
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
        }
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add Apps…")
        panel.prompt = String(localized: "Choose", comment: "Open panel button: choose the selected app")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        services.preferences.overlaySuppressedBundleIDs.formUnion(ids)
        selection = ids.first
    }
}
