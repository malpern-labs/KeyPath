import AppKit
import KeyPathCore

/// The prompts KeyPath shows before running a script for the first time, or
/// before a link from another app performs a guarded action.
///
/// A prompt never blocks: it is a window (FloatingQuestion), not a modal
/// run loop, so the engine's event reader and every other main-actor task keep
/// running while the user decides. One prompt shows at a time; a request that
/// arrives while one is open is cancelled.
@MainActor
enum ActionConfirmationPrompts {
    private static var isShowing = false

    static func confirmScript(_ request: ScriptConfirmation) {
        present(onBusy: request.cancel) {
            FloatingQuestion.show(
                title: String(localized: "Run this script?"),
                message: String(localized: """
                \(request.path)

                Scripts can run any command, and read or change your files. Run it only if you trust it. \
                "Always Allow" remembers this script; if it changes, KeyPath asks again.
                """),
                choices: [
                    .init(title: String(localized: "Run Once"), identifier: "script-confirm-run-once-button"),
                    .init(title: String(localized: "Always Allow"), identifier: "script-confirm-always-allow-button"),
                    .init(title: String(localized: "Cancel"), identifier: "script-confirm-cancel-button")
                ]
            ) { index in
                promptClosed()
                switch index {
                case 0: request.runOnce()
                case 1: request.alwaysAllow()
                default: request.cancel()
                }
            }
        }
    }

    static func confirmExternalAction(_ request: ExternalActionConfirmation) {
        present(onBusy: request.deny) {
            if let virtualKey = request.virtualKey {
                FloatingQuestion.show(
                    title: String(localized: "Allow another app to press the virtual key “\(virtualKey)”?"),
                    message: String(localized: """
                    A keypath:// link from another app asked for this. A virtual key does whatever your config binds to it, \
                    which can include running a script. Links can come from web pages and documents, so allow this only if \
                    you started it, for example from Raycast or Hammerspoon. "Always Allow" lets links from other apps press \
                    virtual keys without asking; you can turn that off in Settings.
                    """),
                    choices: [
                        .init(title: String(localized: "Allow"), identifier: "link-confirm-allow-button"),
                        .init(title: String(localized: "Always Allow"), identifier: "link-confirm-always-allow-button"),
                        .init(title: String(localized: "Don't Allow"), identifier: "link-confirm-deny-button")
                    ]
                ) { index in
                    promptClosed()
                    switch index {
                    case 0: request.allow()
                    case 1: request.alwaysAllow?()
                    default: request.deny()
                    }
                }
            } else {
                FloatingQuestion.show(
                    title: String(localized: "Allow this KeyPath action?"),
                    message: String(localized: """
                    Another app asked KeyPath to perform this action. Links can come from web pages and documents. \
                    Continue only if you recognize the request.

                    \(request.actionDescription ?? "KeyPath action")
                    """),
                    choices: [
                        .init(title: String(localized: "Allow Once"), identifier: "link-action-confirm-allow-button"),
                        .init(title: String(localized: "Don't Allow"), identifier: "link-action-confirm-deny-button")
                    ]
                ) { index in
                    promptClosed()
                    if index == 0 { request.allow() } else { request.deny() }
                }
            }
        }
    }

    static func promptClosed() {
        isShowing = false
    }

    static func present(
        onBusy: @escaping () -> Void,
        _ show: @escaping @MainActor () -> Void
    ) {
        guard !isShowing else {
            AppLogger.shared.log("🛡️ [ActionConfirmationPrompts] A prompt is already open; declining the new request")
            onBusy()
            return
        }
        // Cleared when the prompt is answered.
        isShowing = true
        show()
    }
}
