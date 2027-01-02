import SwiftUI

struct EmergencyStopDialog: View {
    @Environment(\.dismiss) private var dismiss
    let worked: Bool

    var body: some View {
        VStack(spacing: 32) {
            // Header
            VStack(spacing: 16) {
                Image(systemName: worked ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 64))
                    .foregroundColor(worked ? .green : .orange)

                Text(worked ? "Emergency Stop Activated" : "Emergency stop didn’t finish")
                    .font(.title.weight(.bold))

                if worked {
                    Text(
                        "The emergency stop sequence was detected and Kanata has been stopped. Keyboard remapping is now paused."
                    )
                    .font(.body)
                    .foregroundColor(.primary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                } else {
                    Text("Remapping may still be on. Quit KeyPath to stop it.")
                        .font(.body)
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
            }

            if worked {
                Divider()

                VStack(spacing: 24) {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundColor(.green)
                        Text("Keyboard remapping has been safely stopped")
                            .font(.headline)
                            .foregroundColor(.primary)
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        Image(systemName: "info.circle.fill")
                            .font(.title3)
                            .foregroundColor(.blue)
                        Text(
                            "You can restart the service when ready from Settings → Status (Start) or by restarting KeyPath."
                        )
                        .font(.body)
                        Spacer()
                    }

                    // Visual key buttons (smaller when activated)
                    VStack(spacing: 16) {
                        Text("Emergency stop sequence used:")
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        HStack(spacing: 16) {
                            EmergencyStopKeyButton(
                                keyLabel: String(localized: "Left Control"),
                                keySymbol: "⌃",
                                description: String(localized: "Bottom-left", comment: "Keyboard position of the Left Control key"),
                                isSmall: true
                            )

                            Text("+")
                                .font(.title2)
                                .fontWeight(.bold)
                                .foregroundColor(.secondary)

                            EmergencyStopKeyButton(
                                keyLabel: String(localized: "Space", comment: "Key name: the space bar"),
                                keySymbol: "⎵",
                                description: String(localized: "Bottom center", comment: "Keyboard position of the space bar"),
                                isSmall: true
                            )

                            Text("+")
                                .font(.title2)
                                .fontWeight(.bold)
                                .foregroundColor(.secondary)

                            EmergencyStopKeyButton(
                                keyLabel: String(localized: "Escape", comment: "Key name"),
                                keySymbol: "⎋",
                                description: String(localized: "Top-left", comment: "Keyboard position of the Escape key"),
                                isSmall: true
                            )
                        }
                    }
                }
            }

            // OK button
            Button(
                action: {
                    dismiss()
                },
                label: {
                    Text("Got it")
                        .font(.headline)
                        .frame(minWidth: 200)
                        .padding(.vertical, 12)
                }
            )
            .keyboardShortcut(.return)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("emergency-stop-got-it-button")
            .accessibilityLabel("Got it")
        }
        .padding(32)
        .frame(minWidth: 700, maxWidth: 700, minHeight: worked ? 650 : 300)
        .background(.regularMaterial)
    }
}

struct EmergencyStopKeyButton: View {
    let keyLabel: String
    let keySymbol: String
    let description: String
    let isSmall: Bool

    var body: some View {
        VStack(spacing: isSmall ? 6 : 12) {
            // Large key cap
            VStack(spacing: isSmall ? 4 : 8) {
                Text(keySymbol)
                    .font(.system(size: isSmall ? 32 : 48, weight: .medium))
                    .foregroundColor(.primary)

                Text(keyLabel)
                    .font(isSmall ? .subheadline : .headline)
                    .foregroundColor(.primary)
            }
            .frame(width: isSmall ? 100 : 140, height: isSmall ? 70 : 100)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(NSColor.controlBackgroundColor))
                    .shadow(color: .black.opacity(0.2), radius: 4, x: 0, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(.secondary, lineWidth: 2)
            )

            // Description
            Text(description)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

// Preview
#Preview {
    EmergencyStopDialog(worked: false)
        .preferredColorScheme(.light)
}

#Preview("Activated") {
    EmergencyStopDialog(worked: true)
        .preferredColorScheme(.light)
}

#Preview("Dark Mode") {
    EmergencyStopDialog(worked: false)
        .preferredColorScheme(.dark)
}
