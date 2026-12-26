import SwiftUI

/// A delayed dismissal or a second press must never act on a newer change.
struct PackUndoBanner {
    enum Action: Equatable {
        case uninstall
        case reinstall(quickSettingValues: [String: Int])
    }

    struct Entry: Identifiable {
        let id = UUID()
        let action: Action
        let note: String?

        var expectsInstalled: Bool {
            action == .uninstall
        }
    }

    var current: Entry?

    mutating func dismiss(id: UUID) {
        if current?.id == id { current = nil }
    }

    mutating func take(id: UUID, isInstalled: Bool) -> Action? {
        guard let entry = current, entry.id == id else { return nil }
        current = nil
        guard entry.expectsInstalled == isInstalled else { return nil }
        return entry.action
    }
}

// MARK: - Toast overlay

extension PackDetailView {
    @ViewBuilder
    var toastOverlay: some View {
        if let error = errorMessage {
            toastView(
                icon: "exclamationmark.triangle.fill",
                iconColor: .orange,
                message: error,
                action: nil
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .padding(.bottom, 72)
        } else if let entry = undoBanner.current, !isWorking, managingPackName == nil,
                  entry.expectsInstalled == isInstalled
        {
            toastView(
                icon: entry.note == nil ? "checkmark.circle.fill" : "info.circle.fill",
                iconColor: entry.note == nil ? .green : .blue,
                message: entry.note ?? (isInstalled ? installedToastMessage : String(localized: "\(pack.name) turned off.")),
                action: (String(localized: "Undo"), { Task { await undoChange(id: entry.id) } })
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .padding(.bottom, 72)
        }
    }

    var installedToastMessage: String {
        if pack.associatedCollectionID != nil, pack.bindings.isEmpty {
            return String(localized: "\(pack.name) turned on.")
        }
        return pack.bindings.count == 1
            ? String(localized: "\(pack.name) turned on.")
            : String(localized: "\(pack.name) turned on · \(pack.bindings.count) bindings added.")
    }

    func toastView(
        icon: String,
        iconColor: Color,
        message: String,
        action: (label: String, handler: () -> Void)?
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
            if let action {
                Button(action.label, action: action.handler)
                    .buttonStyle(.link)
                    .foregroundStyle(.blue)
                    .accessibilityIdentifier("pack-detail-banner-action")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
    }

    /// Failed saves show their own window. This covers the refusals that don't.
    func showRefusal(_ error: Error, unlessReportedSince before: RuntimeCoordinator.ReportedError?) {
        guard !(error is CancellationError), kanataManager.reportedError == before else { return }
        showTemporaryError(error.localizedDescription)
    }

    func showTemporaryError(_ message: String) {
        withAnimation { errorMessage = message }
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) { errorMessage = nil }
            }
        }
    }
}
