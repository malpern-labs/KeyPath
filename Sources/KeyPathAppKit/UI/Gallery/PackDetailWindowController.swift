import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

@MainActor
final class PackDetailWindowController: NSObject {
    static let shared = PackDetailWindowController()

    private var window: NSWindow?
    private var willCloseObserver: NSObjectProtocol?
    private(set) var currentPackID: String?
    private(set) var openedFromOverlay = false

    /// A question already on screen must not lose the page beneath it, whichever pack is asked for.
    static func keepsCurrentPage(isSamePack: Bool, turningOn: Bool, isAsking: Bool) -> Bool {
        isAsking || (isSamePack && !turningOn)
    }

    /// - Parameter turningOn: The person already asked for the pack, so the page asks its
    ///   question at once instead of waiting for another click.
    func showWindow(pack: Pack, kanataManager: KanataViewModel, fromOverlay: Bool = false, turningOn: Bool = false) {
        if pack.associatedCollectionID == RuleCollectionIdentifier.sequences {
            openPreferencesTab(.openSettingsRules, userInfo: [SettingsNavigationUserInfo.ruleCollectionTarget: SequencesEditState.navigationTarget])
            return
        }
        if let existingWindow = window, existingWindow.isVisible {
            if Self.keepsCurrentPage(
                isSamePack: currentPackID == pack.id,
                turningOn: turningOn,
                isAsking: existingWindow.attachedSheet != nil
            ) {
                existingWindow.makeKeyAndOrderFront(nil)
                return
            }
            // Different pack — replace content in the same window
            openedFromOverlay = fromOverlay
            let content = PackDetailView(pack: pack, showBackToRules: fromOverlay, turningOn: turningOn)
                .environment(kanataManager)
            existingWindow.contentView = NSHostingView(rootView: content)
            existingWindow.title = pack.name
            currentPackID = pack.id
            existingWindow.makeKeyAndOrderFront(nil)
            return
        }

        let content = PackDetailView(pack: pack, showBackToRules: fromOverlay, turningOn: turningOn)
            .environment(kanataManager)

        let hosting = NSHostingView(rootView: content)
        let width = pack.preferredDetailWidth

        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.title = pack.name
        newWindow.titlebarAppearsTransparent = true
        newWindow.titleVisibility = .hidden
        newWindow.contentView = hosting
        newWindow.isReleasedWhenClosed = false
        newWindow.setFrameAutosaveName("KeyPathPackDetailWindow")
        if !newWindow.setFrameUsingName("KeyPathPackDetailWindow") {
            newWindow.center()
        }

        // Don't manage overlay visibility — the Settings container handles that.
        // Pack Detail is opened from the Rules tab (inside Settings), so the
        // overlay is already hidden and should stay hidden until Settings closes.

        openedFromOverlay = fromOverlay

        willCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: newWindow,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.openedFromOverlay == true {
                    LiveKeyboardOverlayController.shared.resetSettingsAutoHideGuard()
                }
                self?.openedFromOverlay = false
                self?.willCloseObserver.map(NotificationCenter.default.removeObserver)
                self?.willCloseObserver = nil
                self?.window = nil
                self?.currentPackID = nil
            }
        }

        if fromOverlay {
            LiveKeyboardOverlayController.shared.autoHideOnceForSettings()
        }

        newWindow.makeKeyAndOrderFront(nil)
        window = newWindow
        currentPackID = pack.id
    }

    var hasWindow: Bool {
        window != nil
    }

    func closeWindow() {
        let wasFromOverlay = openedFromOverlay
        window?.close()
        if wasFromOverlay {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }
}
