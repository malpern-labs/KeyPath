import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

@MainActor
final class PackDetailWindowController: NSObject {
    static let shared = PackDetailWindowController()

    private let page = SingleWindow()
    private let overlay: LiveKeyboardOverlayController
    private(set) var currentPackID: String?
    private(set) var openedFromOverlay = false

    init(overlay: LiveKeyboardOverlayController = .shared) {
        self.overlay = overlay
    }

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
        if let open = page.open, Self.keepsCurrentPage(
            isSamePack: currentPackID == pack.id,
            turningOn: turningOn,
            isAsking: open.attachedSheet != nil
        ) {
            _ = page.bringBack()
            return
        }

        let content = PackDetailView(pack: pack, showBackToRules: fromOverlay, turningOn: turningOn)
            .environment(kanataManager)
        place(NSHostingView(rootView: content), for: pack, fromOverlay: fromOverlay) {
            Self.makeWindow(width: pack.preferredDetailWidth)
        }
    }

    /// Show a page in the open window, or in a new one.
    func place(_ content: NSView, for pack: Pack, fromOverlay: Bool, makeWindow: () -> NSWindow) {
        let existing = page.bringBack()
        openedFromOverlay = fromOverlay
        currentPackID = pack.id
        // From Rules, Settings keeps the keyboard hidden. Otherwise this window does, until it
        // closes, whichever page is in it by then.
        if fromOverlay { overlay.hide(for: .packPage) }

        let window = existing ?? makeWindow()
        window.contentView = content
        window.title = pack.name
        guard existing == nil else { return }
        page.show(window) { [weak self] in
            self?.openedFromOverlay = false
            self?.currentPackID = nil
            self?.overlay.restore(after: .packPage)
        }
    }

    private static func makeWindow(width: CGFloat) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("KeyPathPackDetailWindow")
        if !window.setFrameUsingName("KeyPathPackDetailWindow") {
            window.center()
        }
        return window
    }

    func closeWindow() {
        let wasFromOverlay = openedFromOverlay
        page.close()
        if wasFromOverlay {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }
}
