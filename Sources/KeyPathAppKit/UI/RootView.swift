import SwiftUI

struct RootView: View {
    @State private var pendingRelease: WhatsNewView.Release?
    // Keep lightweight “modal” affordances for menu actions even though the main window is now a splash.
    @State private var showingEmergencyStopDialog = false
    @State private var showingUninstallDialog = false
    @State private var showingSimpleModsDialog = false

    @Environment(KanataViewModel.self) private var kanataVM

    var body: some View {
        SplashView()
            .sheet(item: $pendingRelease) { release in
                WhatsNewView(release: release)
                    .onDisappear {
                        WhatsNewTracker.markAsSeen(release.version)
                    }
            }
            .sheet(isPresented: $showingEmergencyStopDialog) {
                EmergencyStopDialog(isActivated: kanataVM.emergencyStopActivated)
            }
            .sheet(isPresented: $showingUninstallDialog) {
                UninstallKeyPathDialog()
                    .environment(kanataVM)
            }
            .sheet(isPresented: $showingSimpleModsDialog) {
                SimpleModsView(configPath: kanataVM.configPath)
                    .environment(kanataVM)
            }
            .onReceive(NotificationCenter.default.publisher(for: .showEmergencyStop)) { _ in
                showingEmergencyStopDialog = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .showUninstall)) { _ in
                showingUninstallDialog = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .showSimpleMods)) { _ in
                showingSimpleModsDialog = true
            }
            .task {
                pendingRelease = WhatsNewTracker.pendingRelease()
            }
    }
}
