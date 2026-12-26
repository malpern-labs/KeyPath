import AppKit
import KeyPathCore
import KeyPathInstallationWizard
import SwiftUI

/// The Status warning about other copies of KeyPath, with the fix in place:
/// where each copy is, and one button that moves them to the Trash.
struct ExtraAppCopiesView: View {
    @Environment(\.services) private var services
    @Binding var copies: [String]
    let toasts: WizardToastManager
    @State private var confirming = false
    @State private var removing = false

    var body: some View {
        let extras = DuplicateAppDetector.removableCopies(copies)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Extra copies of KeyPath")
                    Text(!extras.isEmpty
                        ? "They can confuse macOS permissions."
                        : copies.contains(DuplicateAppDetector.installedPath)
                        ? "This isn’t the copy in Applications. Quit it and open that one."
                        : "KeyPath isn’t in Applications. Move the copy you want to keep there, then open it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(extras.enumerated()), id: \.element) { index, path in
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    } label: {
                        Text(DuplicateAppDetector.displayLocation(forAppAt: path))
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.link).font(.callout)
                    .help("Show in Finder")
                    .accessibilityHint("Shows this copy in Finder")
                    .accessibilityIdentifier("settings-show-duplicate-\(index)")
                }
                if !extras.isEmpty {
                    Button(removing ? "Moving to Trash…" : "Move to Trash…") { confirming = true }
                        .settingsAction()
                        .disabled(removing)
                        .accessibilityLabel("Move extra copies to Trash")
                        .accessibilityIdentifier("settings-remove-duplicates-button")
                }
            }
        }
        .alert("Move Extra Copies to Trash?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) { Task { await remove(extras) } }
        } message: {
            Text("This copy of KeyPath and your rules stay. You can restore the others from the Trash.")
        }
    }

    private func remove(_ extras: [String]) async {
        removing = true
        defer { removing = false }
        let manager = Foundation.FileManager()
        var removed = 0
        var failed: [URL] = []
        for path in extras where manager.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            do {
                try manager.trashItem(at: url, resultingItemURL: nil)
                removed += 1
            } catch {
                AppLogger.shared.log("⚠️ [ExtraAppCopies] Could not trash \(path): \(error)")
                failed.append(url)
            }
        }
        // Spotlight can still list a copy that has just been moved.
        copies = await services.scanForDuplicateApps().filter { manager.fileExists(atPath: $0) }
        if !failed.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(failed)
            toasts.showError(String(localized: "Some copies couldn’t be moved. Remove them in Finder."))
        } else if removed > 0 {
            toasts.showSuccess(removed == 1
                ? String(localized: "Removed 1 extra copy")
                : String(localized: "Removed \(removed) extra copies"))
        } else {
            toasts.showInfo(String(localized: "No extra copies removed"))
        }
    }
}
