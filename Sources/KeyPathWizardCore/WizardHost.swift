import Foundation
import KeyPathCore
import SwiftUI

/// What the app gives the wizard's pages that the wizard module cannot build
/// itself: two pages that live in the app, the external-Kanata operations, and
/// the Accessibility request. The app's wizard hosts put one in the SwiftUI
/// environment; the default has none of them, so a page shows its fallback.
public struct WizardHost: Sendable {
    /// Signature: (onMigrationComplete(hasRunningKanata), onSkip) -> page
    public var makeKanataMigrationPage: (@MainActor @Sendable (
        @escaping (Bool) -> Void, @escaping () -> Void
    ) -> AnyView)?
    /// Signature: (onImportComplete, onSkip) -> page
    public var makeKarabinerImportPage: (@MainActor @Sendable (
        @escaping () -> Void, @escaping () -> Void
    ) -> AnyView)?
    public var externalKanata: ExternalKanataOperations?
    public var permissionRequests: (any WizardPermissionRequesting)?
    public var restartKeyPath: (@MainActor @Sendable () -> Bool)?

    public init(
        makeKanataMigrationPage: (@MainActor @Sendable (@escaping (Bool) -> Void, @escaping () -> Void) -> AnyView)? = nil,
        makeKarabinerImportPage: (@MainActor @Sendable (@escaping () -> Void, @escaping () -> Void) -> AnyView)? = nil,
        externalKanata: ExternalKanataOperations? = nil,
        permissionRequests: (any WizardPermissionRequesting)? = nil,
        restartKeyPath: (@MainActor @Sendable () -> Bool)? = nil
    ) {
        self.makeKanataMigrationPage = makeKanataMigrationPage
        self.makeKarabinerImportPage = makeKarabinerImportPage
        self.externalKanata = externalKanata
        self.permissionRequests = permissionRequests
        self.restartKeyPath = restartKeyPath
    }
}

/// Finding and stopping a Kanata that KeyPath did not start.
public struct ExternalKanataOperations: Sendable {
    public var info: @Sendable () async throws -> WizardSystemPaths.RunningKanataInfo?
    public var stop: @Sendable (WizardSystemPaths.RunningKanataInfo) async -> Result<Void, Error>
    public var isRunning: @Sendable () async -> Bool?

    public init(
        info: @escaping @Sendable () async throws -> WizardSystemPaths.RunningKanataInfo?,
        stop: @escaping @Sendable (WizardSystemPaths.RunningKanataInfo) async -> Result<Void, Error>,
        isRunning: @escaping @Sendable () async -> Bool?
    ) {
        self.info = info
        self.stop = stop
        self.isRunning = isRunning
    }

    /// Verified absence satisfies the stop page; a failed read never does.
    @MainActor
    public func prepareStop(onNoProcess: () -> Void) async throws -> WizardSystemPaths.RunningKanataInfo? {
        let process = try await info()
        try Task.checkCancellation()
        if process == nil { onNoProcess() }
        return process
    }
}

private struct WizardHostKey: EnvironmentKey {
    static let defaultValue = WizardHost()
}

public extension EnvironmentValues {
    var wizardHost: WizardHost {
        get { self[WizardHostKey.self] }
        set { self[WizardHostKey.self] = newValue }
    }
}
