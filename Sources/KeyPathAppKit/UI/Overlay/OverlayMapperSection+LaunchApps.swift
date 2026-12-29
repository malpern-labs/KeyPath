import AppKit
import SwiftUI

extension OverlayMapperSection {
    // MARK: - Launch Apps Expanded Content

    /// Content shown when Launch Apps section is expanded
    var launchAppsExpandedContent: some View {
        let query = viewModel.launchAppSearchText.trimmingCharacters(in: .whitespaces)
        let filteredApps = query.isEmpty
            ? knownApps
            : knownApps.filter { $0.name.localizedCaseInsensitiveContains(query) }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                launchAppSearchField
                Button("Add App...") { pickAppForOutput() }
                    .fixedSize()
                    .accessibilityIdentifier("overlay-add-app-button")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            ScrollView {
                if knownApps.isEmpty {
                    Text("No apps configured yet")
                        .foregroundStyle(.secondary)
                        .padding()
                } else if filteredApps.isEmpty {
                    Text("No apps match “\(query)”")
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    LazyVGrid(columns: [GridItem(filteredApps.count == 1 ? .flexible() : .adaptive(minimum: 205), spacing: 4)], spacing: 2) {
                        ForEach(filteredApps, id: \.kanataOutput) { app in
                            knownAppRow(app)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
            }
            .id(query)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// Search box that filters the known-apps list by name.
    private var launchAppSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            AutoFocusTextField(text: $viewModel.launchAppSearchText)
                .frame(height: 18)
                .accessibilityLabel("Search apps")
                .accessibilityIdentifier("overlay-launch-app-search")
            if !viewModel.launchAppSearchText.isEmpty {
                Button {
                    viewModel.launchAppSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityIdentifier("overlay-launch-app-search-clear")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    /// Button for a known app in the list
    private func knownAppRow(_ app: AppLaunchInfo) -> some View {
        let isSelected = viewModel.outputPickerTarget == .tap
            ? viewModel.selectedApp?.bundleIdentifier == app.bundleIdentifier
            : pickerAddedAction == app.kanataOutput
        let appIdentifier = (app.bundleIdentifier ?? app.name)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        return Button {
            selectKnownOutputApp(app)
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: app.icon)
                    .resizable()
                    .frame(width: 20, height: 20)
                Text(app.name)
                    .font(.body)
                    .lineLimit(1)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(LayerPickerItemButtonStyle())
        .focusable(false)
        .help(app.name)
        .accessibilityIdentifier("overlay-known-app-\(appIdentifier)")
    }

    func selectKnownOutputApp(_ app: AppLaunchInfo) {
        if applyToAddedRow(app.kanataOutput) { return }
        viewModel.selectOutputApp(app)
        isSystemActionPickerOpen = false
    }

    func loadKnownApps() {
        Task {
            knownApps = await AppLaunchInfo.knownApps(in: services.appKeymapStore)
        }
    }
}
