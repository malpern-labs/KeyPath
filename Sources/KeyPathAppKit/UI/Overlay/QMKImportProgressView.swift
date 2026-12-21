import SwiftUI

/// Shown while a keyboard picked from QMK search is being downloaded.
/// A lookup can take many seconds on a slow connection, so the wait is visible.
struct QMKImportProgressView: View {
    let name: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Getting \(name)…")
                .font(.body)
                .foregroundColor(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(NSColor.controlBackgroundColor))
                .shadow(color: .black.opacity(0.2), radius: 8, x: 0, y: 4)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("qmk-import-progress")
    }
}
