import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class CapsWordCursorIndicator {
    static let shared = CapsWordCursorIndicator()
    nonisolated static let preferenceKey = "KeyPath.capsWordCursorIndicatorEnabled"

    private let accessibilityQueue = DispatchQueue(label: "com.keypath.caps-word-cursor")
    private var engineObserver: NotificationCenter.ObservationToken?
    private var tracking: Task<Void, Never>?
    private var panel: CapsWordCursorPanel?
    private var active = false
    private var focusGeneration = 0
    private var isReadingCaret = false

    private init() {}

    func start() {
        guard engineObserver == nil else { return }
        engineObserver = NotificationCenter.default.addObserver(for: KanataCapsWordChange.self) { [weak self] change in
            self?.active = change.active
            self?.updateTracking()
        }
        _ = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTracking() }
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        _ = workspaceCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.focusGeneration += 1
                self?.panel?.orderOut(nil)
            }
        }
        _ = workspaceCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.active = false
                self?.updateTracking()
            }
        }
    }

    private var enabled: Bool {
        UserDefaults.standard.bool(forKey: Self.preferenceKey)
    }

    private func updateTracking() {
        guard active, enabled else {
            tracking?.cancel()
            tracking = nil
            panel?.orderOut(nil)
            return
        }
        guard tracking == nil else { return }
        tracking = Task { [weak self] in
            while let self, !Task.isCancelled {
                await refreshPosition()
                try? await Task.sleep(for: .milliseconds(65))
            }
        }
    }

    /// Same-process AX queries can synchronously invoke our MainActor UI
    /// callbacks on the background queue used for other applications.
    nonisolated static func caretTarget(frontmost: pid_t?, own: pid_t) -> pid_t? {
        guard let frontmost, frontmost > 0, frontmost != own else { return nil }
        return frontmost
    }

    private func refreshPosition() async {
        guard !IsSecureEventInputEnabled(),
              let pid = Self.caretTarget(frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier, own: getpid())
        else {
            panel?.orderOut(nil)
            return
        }
        guard !isReadingCaret else { return }
        isReadingCaret = true
        defer { isReadingCaret = false }
        let generation = focusGeneration
        // Some editors expose bounds without sending selection-change notifications.
        // Poll only while Caps Word is on, with bounded AX calls off the UI thread.
        let caret = await withCheckedContinuation { continuation in
            accessibilityQueue.async {
                continuation.resume(returning: Self.readCaret(for: pid))
            }
        }
        guard !Task.isCancelled, active, enabled else { return }
        guard generation == focusGeneration,
              !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let caret, let primary = NSScreen.screens.first
        else {
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? CapsWordCursorPanel()
        self.panel = panel
        guard let frame = CapsWordCursorPlacement.frame(
            at: caret, badge: panel.frame.size, visibleScreens: NSScreen.screens.map(\.visibleFrame),
            primaryScreenTop: primary.frame.maxY
        ) else {
            panel.orderOut(nil)
            return
        }
        panel.show(at: frame.origin)
    }

    private nonisolated static func readCaret(for pid: pid_t) -> CGRect? {
        guard !IsSecureEventInputEnabled() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.075)
        guard let element = focusedElement(in: app) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.075)

        var role: CFTypeRef?
        var subrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
              let role = role as? String, role != kAXSecureTextFieldSubrole
        else { return nil }
        let subroleResult = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard [.success, .noValue, .attributeUnsupported].contains(subroleResult),
              (subrole as? String) != kAXSecureTextFieldSubrole
        else { return nil }

        var selection: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selection) == .success,
              let selection, CFGetTypeID(selection) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(selection as! AXValue, .cfRange, &range), range.location >= 0, range.length == 0 else { return nil }

        var boundsValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, selection, &boundsValue
        ) == .success, let boundsValue, CFGetTypeID(boundsValue) == AXValueGetTypeID(),
                           let current = focusedElement(in: app), CFEqual(current, element)
        else { return nil }
        var bounds = CGRect.zero
        return AXValueGetValue(boundsValue as! AXValue, .cgRect, &bounds) ? bounds : nil
    }

    private nonisolated static func focusedElement(in app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }
}

enum CapsWordCursorPlacement {
    static func frame(at caret: CGRect, badge: CGSize, visibleScreens: [CGRect], primaryScreenTop: CGFloat,
                      gap: CGFloat = 16) -> CGRect?
    {
        guard caret.height > 0, [caret.minX, caret.minY, caret.height, caret.width].allSatisfy(\.isFinite) else { return nil }
        // Accessibility measures from the top of the primary screen. AppKit measures from its bottom.
        let top = primaryScreenTop - caret.minY
        let bottom = top - caret.height
        guard let screen = visibleScreens.first(where: { $0.contains(CGPoint(x: caret.midX, y: (top + bottom) / 2)) }),
              badge.width <= screen.width
        else { return nil }

        // The default gap keeps clear of the line in editors whose AX caret bounds sit inside the glyphs.
        let below = bottom - gap - badge.height
        let y = below >= screen.minY ? below : top + gap
        guard y + badge.height <= screen.maxY else { return nil }
        let x = min(max(caret.minX, screen.minX), screen.maxX - badge.width)
        return CGRect(origin: CGPoint(x: x, y: y), size: badge)
    }
}

@MainActor
private final class CapsWordCursorPanel: NSPanel {
    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    init() {
        let content = NSHostingView(rootView: CapsWordCursorBadge())
        super.init(
            contentRect: CGRect(origin: .zero, size: content.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        contentView = content
    }

    func show(at origin: CGPoint) {
        if frame.origin != origin { setFrameOrigin(origin) }
        guard !isVisible else { return }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        alphaValue = animate ? 0 : 1
        orderFrontRegardless()
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.11
                animator().alphaValue = 1
            }
        }
    }
}

private struct CapsWordCursorBadge: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Label("Caps Word", systemImage: "capslock")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                let shape = RoundedRectangle(cornerRadius: 7)
                if reduceTransparency || contrast == .increased {
                    shape.fill(Color(nsColor: .windowBackgroundColor))
                } else {
                    shape.fill(.regularMaterial)
                }
                shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.7 : 0.14))
            }
            .fixedSize()
            .accessibilityLabel("Caps Word active")
    }
}
