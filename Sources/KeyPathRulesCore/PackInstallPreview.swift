import Foundation

/// What installing a pack would change, decided by the admission engine before
/// anything is written (phase 4c; ADR-039 §5; decision 4).
///
/// One click when nothing the user already has would change; a preview with
/// choices only when a verdict needs one or blocks; automatic resolutions are
/// summarised afterwards.
public struct PackInstallPreview: Sendable {
    public enum Binding: Hashable, Sendable {
        case rule(input: String)
        case mapping(collectionID: UUID, input: String)
        case chord(collectionID: UUID, chordID: UUID)
    }

    public struct SkipOption: Identifiable, Equatable, Sendable {
        public let id: Binding
        public let label: String

        package init(id: Binding, label: String) {
            self.id = id
            self.label = label
        }
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let severity: AdmissionVerdict.Severity
        public let presentation: AdmissionPresentation

        public let skipOptions: [SkipOption]

        package init(severity: AdmissionVerdict.Severity, presentation: AdmissionPresentation, skipOptions: [SkipOption] = []) {
            self.severity = severity
            self.presentation = presentation
            self.skipOptions = skipOptions
        }
    }

    public struct Replacement: Sendable {
        public let packID: String
        public let name: String
        public let explanation: String

        package init(packID: String, name: String, explanation: String) {
            self.packID = packID
            self.name = name
            self.explanation = explanation
        }
    }

    package struct ManagedSettingDecision: Sendable {
        package let previousConfiguration: RuleCollectionConfiguration
        package let useRecommended: Bool

        package init(previousConfiguration: RuleCollectionConfiguration, useRecommended: Bool) {
            self.previousConfiguration = previousConfiguration
            self.useRecommended = useRecommended
        }
    }

    public let packID: String
    public let items: [Item]
    public let replacement: Replacement?
    /// Collections and custom rules the user may turn off to proceed.
    public let disableOptions: [(subject: AdmissionSubject, id: UUID, label: String)]
    /// Installed packs the user may remove to proceed.
    public let removeOptions: [(packID: String, label: String)]
    package var managedSettingDecisions: [UUID: ManagedSettingDecision] = [:]

    package init(
        packID: String,
        items: [Item],
        replacement: Replacement? = nil,
        disableOptions: [(subject: AdmissionSubject, id: UUID, label: String)],
        removeOptions: [(packID: String, label: String)]
    ) {
        self.packID = packID
        self.items = items
        self.replacement = replacement
        self.disableOptions = disableOptions
        self.removeOptions = removeOptions
    }

    public var isBlocked: Bool {
        items.contains { $0.severity == .blocking }
    }

    public var needsChoice: Bool {
        replacement != nil || items.contains { $0.severity == .needsChoice }
    }

    /// Decision 4: only a choice or a block interrupts a one-click install.
    public var requiresConfirmation: Bool {
        isBlocked || needsChoice
    }

    /// Lines worth showing after a one-click install (automatic resolutions).
    public var summaryLines: [String] {
        items.filter { $0.severity == .automatic }.map(\.presentation.explanation)
    }

    public var blockingItems: [Item] {
        items.filter { $0.severity == .blocking }
    }
}

/// How `PackInstaller.install` applies admission.
public enum PackInstallAdmission: Sendable {
    /// Compute a preview; proceed only if it needs no confirmation, else throw
    /// `InstallError.needsReview`. The UI paths use this.
    case checked
    /// The user reviewed this preview and chose which changes to apply.
    case confirmed(disablingCollections: Set<UUID>, disablingRules: Set<UUID>, removingPacks: Set<String>,
                   skippingBindings: Set<PackInstallPreview.Binding> = [])
    /// Install as before this phase: pack wins silently. For guided onboarding
    /// and programmatic callers that manage their own confirmation.
    case unchecked
}
