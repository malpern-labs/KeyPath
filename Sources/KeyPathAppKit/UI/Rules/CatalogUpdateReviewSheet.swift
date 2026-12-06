import KeyPathRulesCore
import SwiftUI

struct CatalogUpdateReviewSheet: View {
    let preview: CatalogUpdatePreview
    let onApply: () async -> CatalogUpdateApplicationResult

    @Environment(\.dismiss) private var dismiss
    @State private var isApplying = false
    @State private var result: CatalogUpdateApplicationResult?
    @State private var comparisonHeight: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Update \(preview.existing.name)?")
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if !preview.existing.isEnabled {
                Text("This rule is off. The update takes effect when you turn it on.")
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                        Text("Current").accessibilityAddTraits(.isHeader)
                        Text("With update").accessibilityAddTraits(.isHeader)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                    ForEach(preview.changes.indices, id: \.self) { index in
                        let change = preview.changes[index]
                        Divider().gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            Text(change.title)
                                .fontWeight(.medium)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: 112, alignment: .leading)
                            changeValue(change.current, heading: String(localized: "Current"))
                            changeValue(change.proposed, heading: String(localized: "With update"))
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    comparisonHeight = height
                }
            }
            .frame(height: min(comparisonHeight, 320))

            if preview.isPackManaged {
                Text("Update this rule through its pack.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if let conflict = preview.conflictDescription {
                Label(conflict, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let result {
                feedback(for: result)
            }

            HStack {
                if result?.saveResult.success == true {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("catalog-update-done-button")
                } else {
                    Button("Keep Current") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isApplying)
                        .accessibilityIdentifier("catalog-update-keep-current-button")

                    Spacer()

                    if isApplying {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Applying update")
                    }
                    Button("Apply Update", action: applyUpdate)
                        .buttonStyle(.borderedProminent)
                        .disabled(!preview.canApply || isApplying)
                        .accessibilityIdentifier("catalog-update-apply-button")
                }
            }
        }
        .padding(24)
        .frame(minWidth: 420, idealWidth: 520, maxWidth: 580)
        .interactiveDismissDisabled(isApplying)
    }

    private func changeValue(_ value: String, heading: String) -> some View {
        let label = value.isEmpty ? String(localized: "None") : value
        return Text(label)
            .foregroundStyle(value.isEmpty ? .secondary : .primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("\(heading), \(label)")
    }

    private func feedback(for result: CatalogUpdateApplicationResult) -> some View {
        let message: String = if result.saveResult.success {
            switch result.saveResult.reloadResult?.disposition {
            case .applied: String(localized: "Update applied.")
            case .pending: String(localized: "Update saved. It takes effect when remapping resumes.")
            default: String(localized: "Update saved.")
            }
        } else {
            CatalogUpdateFeedback.failureMessage(for: result.saveResult)
        }
        return Text(message)
            .font(.callout)
            .foregroundColor(!result.saveResult.success && CatalogUpdateFeedback.isUnrecoveredFailure(result.saveResult) ? .red : .secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func applyUpdate() {
        guard preview.canApply, !isApplying else { return }
        isApplying = true
        result = nil
        Task {
            result = await onApply()
            isApplying = false
        }
    }
}

enum CatalogUpdateFeedback {
    /// True for the plain "could not apply" failure, which is shown in red.
    /// Restored-state outcomes are shown as secondary text.
    static func isUnrecoveredFailure(_ result: SaveResult) -> Bool {
        switch result.recoveryResult {
        case .restoredPreviousRuleState, .ruleStateRecoveryFailed: false
        default: true
        }
    }

    static func failureMessage(for result: SaveResult) -> String {
        switch result.recoveryResult {
        case let .restoredPreviousRuleState(reloadResult):
            String(localized: "The catalog update was not accepted. Your previous rules were restored.\(runtimeRecoveryMessage(reloadResult))")
        case .ruleStateRecoveryFailed:
            String(localized: "The catalog update was not accepted, and restoring your previous rules also failed. Please review your configuration and backup.")
        default:
            String(localized: "Could not apply the catalog update: \(result.error?.localizedDescription ?? String(localized: "Unknown error"))")
        }
    }

    private static func runtimeRecoveryMessage(_ result: ReloadResult?) -> String {
        switch result?.disposition {
        case .applied: String(localized: " The restored rules are running.")
        case .pending: String(localized: " The restored rules are saved and will apply when the engine is available.")
        case .rejected: String(localized: " The engine rejected the restored rules.")
        case .failed: String(localized: " The restored rules could not be applied to the engine.")
        case nil: ""
        }
    }
}
