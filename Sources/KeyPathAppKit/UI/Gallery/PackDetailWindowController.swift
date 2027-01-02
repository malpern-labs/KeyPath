import AppKit
import KeyPathCore
import KeyPathRulesCore
import SwiftUI

@MainActor
final class PackDetailWindowController: NSObject {
    static let shared = PackDetailWindowController()

    private let page = SingleWindow()
    private let overlay: LiveKeyboardOverlayController
    private var packSwitch: PackSwitch?
    /// What pages that are gone still had to do.
    private var leftToDo: Task<Void, Never>?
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
        if bringBackCurrentPage(for: pack, turningOn: turningOn) { return }

        let packSwitch = PackSwitch(undo: { change in
            let reported = kanataManager.ruleFailure
            do {
                let manager = kanataManager.underlyingManager.ruleCollectionsManager
                return try await PackInstaller.shared.undo(change, manager: manager, installedPackTracker: manager.installedPackTracker)
            } catch {
                // A failed save has already shown its own window.
                throw kanataManager.ruleFailure == reported ? error : CancellationError()
            }
        }, tellWithoutPage: { RuleQuestionWindow.showFailure($0, whileLoading: false) })
        let content = PackDetailView(pack: pack, packSwitch: packSwitch, showBackToRules: fromOverlay, turningOn: turningOn)
            .environment(kanataManager)
        place(NSHostingView(rootView: content), for: pack, packSwitch: packSwitch, fromOverlay: fromOverlay) {
            Self.makeWindow(width: pack.preferredDetailWidth)
        }
    }

    func bringBackCurrentPage(for pack: Pack, turningOn: Bool) -> Bool {
        guard let open = page.open, Self.keepsCurrentPage(
            isSamePack: currentPackID == pack.id,
            turningOn: turningOn,
            isAsking: open.attachedSheet != nil
        ) else { return false }
        overlay.leaveFrontAfterLauncher()
        _ = page.bringBack()
        return true
    }

    /// Show a page in the open window, or in a new one.
    func place(_ content: NSView, for pack: Pack, packSwitch: PackSwitch, fromOverlay: Bool, makeWindow: () -> NSWindow) {
        overlay.leaveFrontAfterLauncher()
        let existing = page.bringBack()
        leavePage()
        self.packSwitch = packSwitch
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
            self?.leavePage()
            self?.openedFromOverlay = false
            self?.currentPackID = nil
            self?.overlay.restore(after: .packPage)
        }
    }

    private func leavePage() {
        guard let left = packSwitch?.pageClosed() else { return }
        packSwitch = nil
        let earlier = leftToDo
        leftToDo = Task {
            await earlier?.value
            await left.value
        }
    }

    /// Call before quitting. A question still open counts as Cancel, and the packs it replaced come
    /// back first: once KeyPath has quit, nothing else would turn them on again.
    /// Waits this long at most: turning remapping off comes after this, and matters more.
    func finishBeforeQuitting(within limit: Duration = .seconds(3)) async {
        let (ended, end) = AsyncStream<Void>.makeStream()
        let work = Task {
            // A change that has begun can still end in a question.
            await packSwitch?.queue.run {}
            // KeyPath may be staying open after all.
            guard !Task.isCancelled else { return }
            if packSwitch?.isAsking == true { page.close() }
            page.finishClosing()
            await leftToDo?.value
            end.finish()
        }
        let timer = Task {
            guard await (try? Task.sleep(for: limit)) != nil else { return }
            AppLogger.shared.error("❌ [PackDetail] Quitting before a pack change ended")
            work.cancel()
            end.finish()
        }
        for await _ in ended {}
        timer.cancel()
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
            openPreferencesTab(.openSettingsRules)
        }
    }
}
