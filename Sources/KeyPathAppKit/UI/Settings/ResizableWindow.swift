import AppKit
import SwiftUI

/// Lets the user drag the Settings window taller or shorter, within the
/// content's own size limits. SwiftUI's `Settings` scene removes `.resizable`
/// whenever it updates the window, so this puts it back.
struct ResizableWindow: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        ResizableWindowView()
    }

    func updateNSView(_: NSView, context _: Context) {}
}

final class ResizableWindowView: NSView {
    private var observation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observation = window?.observe(\.styleMask, options: [.initial, .new]) { window, _ in
            MainActor.assumeIsolated {
                if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
            }
        }
    }
}
