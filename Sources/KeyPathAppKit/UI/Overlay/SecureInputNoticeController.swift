import AppKit
import ApplicationServices
import KeyPathCore
import Observation
import SwiftUI

/// Tells people why their keys are back to normal while macOS Secure Input
/// pauses remapping: a short badge at a password field, or a message when an
/// app holds Secure Input anywhere else.
@MainActor
final class SecureInputNoticeController {
    static let shared = SecureInputNoticeController()

    private let accessibilityQueue = DispatchQueue(label: "com.keypath.secure-input-notice")
    private var observation: Task<Void, Never>?
    private var tracking: Task<Void, Never>?
    private var policy: SecureInputNoticePolicy?
    private var badge: SecureInputPanel?
    private var message: SecureInputPanel?
    private var messageApp: SecureInputApp??

    private init() {}

    func start(lifecycle: ServiceLifecycleCoordinator, activeKeymapId: @escaping @MainActor () -> String) {
        guard observation == nil else { return }
        let pauses = Observations { lifecycle.secureInputPause }
        observation = Task { [weak self] in
            for await pause in pauses {
                self?.track(pause, activeKeymapId: activeKeymapId)
            }
        }
    }

    private func track(_ pause: ServiceLifecycleCoordinator.SecureInputPause?, activeKeymapId: @escaping @MainActor () -> String) {
        tracking?.cancel()
        tracking = nil
        guard let pause else {
            show(.none)
            return
        }
        tracking = Task { [weak self] in
            while let self, !Task.isCancelled {
                await update(pausedSince: pause.since, activeKeymapId: activeKeymapId())
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func update(pausedSince: Date, activeKeymapId: String) async {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let field = await fieldFrame(in: CapsWordCursorIndicator.caretTarget(frontmost: pid, own: getpid()))
        let badgeFrame = field.flatMap(badgeFrame(at:))
        guard !Task.isCancelled else { return }

        let preferences = PreferencesService.shared
        var policy = policy ?? SecureInputNoticePolicy(badgesShown: preferences.secureInputBadgeCount)
        let notice = policy.notice(for: .init(
            now: Date(), pausedSince: pausedSince,
            screenLocked: session?["CGSSessionScreenIsLocked"] as? Bool ?? false,
            field: field, fieldIsVisible: badgeFrame != nil, app: Self.holder(in: session),
            alwaysShow: preferences.alwaysShowSecureInputBadge,
            usesAlternativeLayout: Self.isAlternativeLayout(activeKeymapId)
        ))
        self.policy = policy
        if preferences.secureInputBadgeCount != policy.badgesShown {
            preferences.secureInputBadgeCount = policy.badgesShown
        }
        show(notice, badgeFrame: badgeFrame)
    }

    nonisolated static func isAlternativeLayout(_ keymapId: String) -> Bool {
        ![LogicalKeymap.qwertyUSId, LogicalKeymap.systemId].contains(keymapId)
    }

    // MARK: - What macOS reports

    private static func holder(in session: [String: Any]?) -> SecureInputApp? {
        guard let pid = (session?["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, pid > 0,
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return SecureInputApp(bundleID: app.bundleIdentifier, name: app.localizedName)
    }

    private func fieldFrame(in pid: pid_t?) async -> CGRect? {
        guard let pid else { return nil }
        return await withCheckedContinuation { continuation in
            accessibilityQueue.async { continuation.resume(returning: Self.readFieldFrame(for: pid)) }
        }
    }

    /// Reads only where the focused password field is, never what it contains.
    private nonisolated static func readFieldFrame(for pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let focused = attribute(kAXFocusedUIElementAttribute, of: app),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.1)
        guard attribute(kAXSubroleAttribute, of: element) as? String == kAXSecureTextFieldSubrole,
              let position = attribute(kAXPositionAttribute, of: element), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(kAXSizeAttribute, of: element), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }

    private nonisolated static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    // MARK: - Windows

    private func show(_ notice: SecureInputNoticePolicy.Notice, badgeFrame: CGRect? = nil) {
        if notice == .badge, let badgeFrame { badgePanel().show(at: badgeFrame.origin) } else { badge?.orderOut(nil) }
        if case let .message(app) = notice {
            showMessage(for: app)
        } else {
            message?.orderOut(nil)
            message = nil
            messageApp = nil
        }
    }

    private func badgePanel() -> SecureInputPanel {
        let panel = badge ?? SecureInputPanel(content: SecureInputBadge(), clickable: false)
        badge = panel
        return panel
    }

    /// Nil when the field is off screen or there is no room beside it.
    private func badgeFrame(at field: CGRect) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        return SecureInputBadgePlacement.frame(
            beside: field, badge: badgePanel().frame.size, visibleScreens: NSScreen.screens.map(\.visibleFrame),
            primaryScreenTop: primary.frame.maxY
        )
    }

    private func showMessage(for app: SecureInputApp?) {
        guard messageApp != .some(app) else { return }
        message?.orderOut(nil)
        let content = SecureInputMessage(app: app) { [weak self] in
            self?.policy?.dismissMessage(for: app)
            self?.show(.none)
        }
        let panel = SecureInputPanel(content: content, clickable: true)
        message = panel
        messageApp = .some(app)
        guard let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        // Notification banners cover the top right corner.
        panel.show(at: CGPoint(x: screen.midX - panel.frame.width / 2, y: screen.maxY - panel.frame.height - 12))
    }
}

@MainActor
private final class SecureInputPanel: NSPanel {
    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    init(content: some View, clickable: Bool) {
        let hosting = SecureInputHostingView(rootView: content)
        super.init(
            contentRect: CGRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = !clickable
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Password dialogs float above ordinary panels.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = hosting
    }

    func show(at origin: CGPoint) {
        if frame.origin != origin { setFrameOrigin(origin) }
        guard !isVisible else { return }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        alphaValue = animate ? 0 : 1
        orderFrontRegardless()
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                animator().alphaValue = 1
            }
        }
    }
}

/// The panel never becomes key, so its close button must accept the first click.
private final class SecureInputHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }
}

private struct SecureInputBackground: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.background {
            let shape = RoundedRectangle(cornerRadius: cornerRadius)
            if reduceTransparency || contrast == .increased {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                shape.fill(.regularMaterial)
            }
            shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.7 : 0.14))
        }
    }
}

struct SecureInputBadge: View {
    var body: some View {
        Label("Original keys here. macOS protects password fields.", systemImage: "lock.fill")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .modifier(SecureInputBackground(cornerRadius: 7))
            .fixedSize()
    }
}

struct SecureInputMessage: View {
    let app: SecureInputApp?
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.secondary)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("Remapping is paused").font(.headline)
                Text(Self.explanation(for: app))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.caption.weight(.semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("secure-input-message-close")
        }
        .padding(14)
        .frame(width: 340)
        .modifier(SecureInputBackground(cornerRadius: 12))
    }

    nonisolated static func explanation(for app: SecureInputApp?) -> String {
        guard let name = app?.displayName else {
            return String(localized: "macOS is protecting what you type, so your original keys are active. Remapping comes back when it finishes.")
        }
        if app?.hasSecureKeyboardEntryMenu == true {
            return String(localized: "\(name) is protecting what you type, so your original keys are active. To remap here, turn off Secure Keyboard Entry in the \(name) menu.")
        }
        return String(localized: "\(name) is protecting what you type, so your original keys are active. If this stays after you finish typing a password, quit and reopen \(name).")
    }
}
