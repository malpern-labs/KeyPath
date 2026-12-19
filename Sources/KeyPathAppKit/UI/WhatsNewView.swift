import SwiftUI

/// Presents the notes selected for this release.
struct WhatsNewView: View {
    @Environment(\.dismiss) private var dismiss

    let release: Release

    struct Release: Identifiable {
        let version: String
        let features: [Feature]
        var id: String {
            version
        }

        init?(version: String) {
            self.version = version
            features = WhatsNewView.featuresForVersion(version)
            guard !features.isEmpty else { return nil }
        }
    }

    struct Feature: Identifiable {
        let id = UUID()
        let icon: String
        let title: String
        let description: String
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            VStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.largeTitle)
                    .foregroundStyle(.blue)
                    .symbolEffect(.pulse)

                Text("What's New in KeyPath")
                    .font(.title2)
                    .fontWeight(.semibold)

                Text("Version \(release.version)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 32)
            .padding(.bottom, 24)

            // Features list
            ScrollView {
                VStack(spacing: 16) {
                    ForEach(release.features) { feature in
                        FeatureRow(feature: feature)
                    }
                }
                .padding(.horizontal, 24)
            }
            .frame(maxHeight: 280)

            Spacer(minLength: 16)

            // Continue button
            Button(action: { dismiss() }) {
                Text("Continue")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("whats-new-continue-button")
            .accessibilityLabel("Continue")
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .frame(width: 400, height: 480)
        .background(.ultraThinMaterial)
    }

    private nonisolated static func featuresForVersion(_ version: String) -> [Feature] {
        if version == "1.0.0-beta1" {
            return [
                Feature(
                    icon: "arrow.triangle.2.circlepath",
                    title: String(localized: "Automatic Updates"),
                    description: String(localized: "KeyPath now updates itself. You'll be notified when new versions are available.")
                ),
                Feature(
                    icon: "wand.and.stars",
                    title: String(localized: "Installation Wizard"),
                    description: String(localized: "Step-by-step setup guides you through permissions and driver installation.")
                ),
                Feature(
                    icon: "keyboard",
                    title: String(localized: "Custom Rules Editor"),
                    description: String(localized: "Create your own keyboard remappings with the built-in config editor.")
                ),
                Feature(
                    icon: "antenna.radiowaves.left.and.right",
                    title: String(localized: "Real-time Feedback"),
                    description: String(localized: "TCP integration with Kanata for instant layer status updates.")
                )
            ]
        }

        return []
    }
}

private struct FeatureRow: View {
    let feature: WhatsNewView.Feature

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: feature.icon)
                .font(.title2)
                .foregroundStyle(.blue)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 4) {
                Text(feature.title)
                    .font(.headline)

                Text(feature.description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Version Tracking

@MainActor
enum WhatsNewTracker {
    private static let lastSeenVersionKey = "KeyPath.lastSeenVersion"

    static func pendingRelease(
        currentVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
        defaults: UserDefaults = .standard
    ) -> WhatsNewView.Release? {
        guard let currentVersion, !currentVersion.isEmpty else { return nil }
        let lastSeen = defaults.string(forKey: lastSeenVersionKey)
        guard lastSeen != currentVersion else { return nil }

        // Record first launches and quiet updates without interrupting the splash.
        guard lastSeen != nil, let release = WhatsNewView.Release(version: currentVersion) else {
            markAsSeen(currentVersion, defaults: defaults)
            return nil
        }
        return release
    }

    static func markAsSeen(_ version: String, defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: lastSeenVersionKey)
    }
}

#Preview {
    if let release = WhatsNewView.Release(version: "1.0.0-beta1") {
        WhatsNewView(release: release)
    }
}
