import KeyPathRulesCore
import SwiftUI
#if os(macOS)
    import AppKit
#endif

/// The feel slider adjusts decision timing. Fast typing protection sets a separate pause.
struct HomeRowTimingSection: View {
    @Binding var config: HomeRowModsConfig
    let showsHrmInsights: Bool
    let onConfigChanged: (HomeRowModsConfig) -> Void

    @Environment(\.services) private var services
    @State private var sliderDebounceTask: Task<Void, Never>?
    @State private var showPerFinger: Bool
    @State private var isEditingHoldDuration = false
    @State private var isEditingIdleWindow = false
    private var hrmObservability = HrmObservabilityService.shared

    init(
        config: Binding<HomeRowModsConfig>,
        showsHrmInsights: Bool = false,
        onConfigChanged: @escaping (HomeRowModsConfig) -> Void
    ) {
        _config = config
        self.showsHrmInsights = showsHrmInsights
        self.onConfigChanged = onConfigChanged
        let timing = config.wrappedValue.timing
        _showPerFinger = State(initialValue: !timing.tapOffsets.isEmpty || !timing.holdOffsets.isEmpty)
    }

    private var feelSliderPosition: Double? {
        TypingFeelMapping.sliderPosition(for: config)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // MARK: - Header

            HStack(spacing: 8) {
                Text("Timing")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                if feelSliderPosition == nil {
                    Text("Custom").font(.caption).foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        config.showExpertTiming.toggle()
                    }
                    updateConfig()
                } label: {
                    Label("Raw values", systemImage: "number")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    config.showExpertTiming
                        ? Color.accentColor.opacity(0.15)
                        : Color.clear
                )
                .foregroundStyle(config.showExpertTiming ? Color.accentColor : .secondary)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(
                            config.showExpertTiming ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.2),
                            lineWidth: 0.5
                        )
                )
                .accessibilityIdentifier("home-row-mods-raw-values-toggle")
                .accessibilityLabel("Raw values mode")
                .accessibilityValue(config.showExpertTiming ? String(localized: "on") : String(localized: "off"))
                .accessibilityAddTraits(config.showExpertTiming ? .isSelected : [])

                if hasNonDefaultTiming {
                    Button {
                        config.timing = .default
                        config.showExpertTiming = false
                        showPerFinger = false
                        updateConfig()
                    } label: {
                        Label("Reset to defaults", systemImage: "arrow.counterclockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("home-row-mods-timing-reset-defaults")
                }
            }

            // MARK: - Composite Timing Slider

            HStack(spacing: 8) {
                Label("Prefer letters", systemImage: "character.cursor.ibeam")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Slider(
                    value: Binding(
                        get: { feelSliderPosition ?? 0.5 },
                        set: { position in
                            TypingFeelMapping.applySliderPosition(position, to: &config)
                            debouncedUpdateConfig()
                        }
                    ),
                    in: 0 ... 1,
                    step: 0.05
                ) { editing in
                    isEditingHoldDuration = editing
                }
                .frame(maxWidth: 250)
                .accessibilityIdentifier("home-row-mods-feel-slider")
                .accessibilityLabel("Home row typing feel")
                .accessibilityValue(timingSliderAccessibilityValue)
                .overlay(alignment: .top) {
                    if isEditingHoldDuration {
                        Text("\(config.timing.holdDelay)ms")
                            .font(.caption.weight(.semibold).width(.condensed))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor))
                            .offset(y: -18)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }

                Label("Prefer modifiers", systemImage: "command")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .animation(.easeInOut(duration: 0.15), value: isEditingHoldDuration)

            // MARK: - Advanced: Independent Sliders

            SettingsDetailRow(
                title: String(localized: "Hold timing"), icon: "timer",
                action: String(localized: "Details…"), identifier: "home-row-mods-adjust-independently-disclosure",
                status: String(localized: "\(config.timing.holdDelay) ms")
            ) {
                VStack(alignment: .leading, spacing: SettingsDesign.rowGap) {
                    // Hold duration
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(config.oppositeHandMode.decisionWindowLabel)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            InfoTip(decisionWindowHelp)
                        }
                        if config.showExpertTiming {
                            HStack(spacing: 16) {
                                if usesTimedTapWindow {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Tap window").font(.caption).foregroundColor(.secondary)
                                        HStack(spacing: 4) {
                                            automationIntegerField(
                                                placeholder: "",
                                                value: Binding(
                                                    get: { config.timing.tapWindow },
                                                    set: { config.timing.tapWindow = $0 }
                                                ),
                                                range: 80 ... 350,
                                                accessibilityIdentifier: "home-row-mods-tap-window-field",
                                                accessibilityLabel: String(localized: "Tap window")
                                            )
                                            Text("ms").font(.caption).foregroundColor(.secondary)
                                        }
                                    }
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(config.oppositeHandMode.decisionWindowLabel).font(.caption).foregroundColor(.secondary)
                                    HStack(spacing: 4) {
                                        automationIntegerField(
                                            placeholder: "",
                                            value: Binding(
                                                get: { config.timing.holdDelay },
                                                set: { config.timing.holdDelay = $0 }
                                            ),
                                            range: 80 ... 350,
                                            accessibilityIdentifier: "home-row-mods-hold-delay-field",
                                            accessibilityLabel: config.oppositeHandMode.decisionWindowLabel
                                        )
                                        Text("ms").font(.caption).foregroundColor(.secondary)
                                    }
                                }
                            }
                        } else {
                            HStack(spacing: 8) {
                                Text("Shorter delay").font(.caption2).foregroundStyle(.secondary)
                                Slider(value: Binding(
                                    get: { Double(config.timing.holdDelay) },
                                    set: {
                                        config.timing.holdDelay = Int($0)
                                        debouncedUpdateConfig()
                                    }
                                ), in: 80 ... 350, step: 5)
                                    .accessibilityIdentifier("home-row-mods-hold-duration-advanced")
                                    .accessibilityLabel(config.oppositeHandMode.decisionWindowLabel)
                                    .accessibilityValue("\(config.timing.holdDelay) ms")
                                Text("Longer delay").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }

                    if config.oppositeHandMode.isEnabled {
                        HStack(spacing: 4) {
                            Toggle("Tap again and hold to repeat", isOn: Binding(
                                get: { config.timing.tapAgainToRepeat },
                                set: { config.timing.tapAgainToRepeat = $0; updateConfig() }
                            ))
                            .toggleStyle(.checkbox)
                            .font(.subheadline)
                            .accessibilityIdentifier("home-row-mods-tap-again-to-repeat")
                            InfoTip(
                                String(localized: "Press the same key twice within \(Int(TimingConfig.repeatWindowMs)) ms. Hold the second press to repeat the letter instead of starting a shortcut.")
                            )
                        }
                    }

                    // Fast typing protection
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Toggle("Fast typing protection", isOn: Binding(
                                get: { config.timing.requirePriorIdleMs > 0 },
                                set: { config.timing.requirePriorIdleMs = $0 ? TimingConfig.defaultPriorIdleMs : 0; updateConfig() }
                            ))
                            .toggleStyle(.checkbox)
                            .font(.subheadline)
                            .accessibilityIdentifier("home-row-mods-fast-typing-protection-toggle")
                            .accessibilityLabel("Fast typing protection")
                            .accessibilityValue(config.timing.requirePriorIdleMs > 0 ? String(localized: "on") : String(localized: "off"))
                            InfoTip(String(localized: "How long to pause after typing before starting a shortcut."))
                        }
                        if config.timing.requirePriorIdleMs > 0 {
                            HStack(spacing: 8) {
                                Text("Shorter pause").font(.caption2).foregroundStyle(.secondary)
                                if config.showExpertTiming {
                                    automationIntegerField(
                                        placeholder: "",
                                        value: Binding(
                                            get: { config.timing.requirePriorIdleMs },
                                            set: { config.timing.requirePriorIdleMs = $0 }
                                        ),
                                        range: 0 ... 500,
                                        accessibilityIdentifier: "home-row-mods-prior-idle-field",
                                        accessibilityLabel: String(localized: "Fast typing protection idle window")
                                    )
                                } else {
                                    Slider(value: Binding(
                                        get: { Double(config.timing.requirePriorIdleMs) },
                                        set: { config.timing.requirePriorIdleMs = Int($0); debouncedUpdateConfig() }
                                    ), in: 1 ... 500, step: 1) { editing in
                                        isEditingIdleWindow = editing
                                    }
                                    .accessibilityIdentifier("home-row-mods-prior-idle-advanced")
                                    .accessibilityLabel("Fast typing protection idle window")
                                    .accessibilityValue("\(config.timing.requirePriorIdleMs) ms")
                                    .overlay(alignment: .top) {
                                        if isEditingIdleWindow {
                                            Text("\(config.timing.requirePriorIdleMs)ms")
                                                .font(.caption.weight(.semibold).width(.condensed))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Capsule().fill(Color.accentColor))
                                                .offset(y: -18)
                                                .allowsHitTesting(false)
                                                .transition(.opacity)
                                        }
                                    }
                                }
                                Text("Longer pause").font(.caption2).foregroundStyle(.secondary)
                            }
                            .animation(.easeInOut(duration: 0.15), value: isEditingIdleWindow)
                        } // requirePriorIdleMs > 0
                    }
                }
            }

            // MARK: - Opposite-Hand Activation

            HStack(spacing: 4) {
                Text("Opposite-hand activation")
                Spacer()
                OppositeHandModeControl(selection: config.oppositeHandMode) { newValue in
                    config.oppositeHandMode = newValue
                    updateConfig()
                }
                .frame(maxWidth: 220)

                InfoTip(
                    String(
                        localized: "Off: Hold resolves by timing, so holding a home-row key can become its modifier by itself.\n\nOn Press: Hold actions activate when you press a key with the other hand. Faster response, but more opinionated.\n\nOn Release: More forgiving — waits for the other-hand key to be released before committing."
                    )
                )
            }

            // MARK: - Quick Tap

            if usesTimedTapWindow {
                Toggle("Favor tap when another key is pressed (quick tap)", isOn: Binding(
                    get: { config.timing.quickTapEnabled },
                    set: { newValue in
                        config.timing.quickTapEnabled = newValue
                        updateConfig()
                    }
                ))
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("home-row-mods-quick-tap-toggle")
                .accessibilityLabel("Favor tap when another key is pressed (quick tap)")
                .accessibilityValue(config.timing.quickTapEnabled ? String(localized: "on") : String(localized: "off"))

                if config.timing.quickTapEnabled {
                    HStack(spacing: 8) {
                        Text("Faster modifiers")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 90, alignment: .trailing)

                        if config.showExpertTiming {
                            automationIntegerField(
                                placeholder: "",
                                value: Binding(
                                    get: { config.timing.quickTapTermMs },
                                    set: { config.timing.quickTapTermMs = $0 }
                                ),
                                range: 0 ... 120,
                                accessibilityIdentifier: "home-row-mods-quick-tap-term-field",
                                accessibilityLabel: String(localized: "Quick tap extra time")
                            )
                        } else {
                            Slider(value: Binding(
                                get: { Double(config.timing.quickTapTermMs) },
                                set: { newValue in
                                    config.timing.quickTapTermMs = Int(newValue)
                                    debouncedUpdateConfig()
                                }
                            ), in: 0 ... 80, step: 5)
                                .accessibilityIdentifier("home-row-mods-quick-tap-term-slider")
                                .accessibilityLabel("Quick tap extra time")
                                .accessibilityValue("\(config.timing.quickTapTermMs) ms")
                        }

                        Text("Fewer misfires")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 90, alignment: .leading)
                    }

                    Text(quickTapHelperText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 88)
                }
            }

            // MARK: - Per-Finger Sensitivity

            Divider()
                .padding(.vertical, 4)

            HStack(spacing: 4) {
                Text("Per-finger sensitivity")
                    .font(.body)

                InfoTip(String(localized: "Add extra delay for slower fingers to the \(config.oppositeHandMode.decisionWindowLabel.lowercased())."))
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(TypingFeelMapping.FingerGroup.allCases, id: \.self) { finger in
                    fingerSliderRow(finger: finger)
                }

                if config.showExpertTiming, hasAnyPerKeyOffsets {
                    Divider()
                        .padding(.vertical, 2)
                    perKeyOffsetFields
                }
            }

            if showsHrmInsights {
                Divider()
                    .padding(.vertical, 4)
                hrmInsightsSection
            }
        }
        .animation(.easeInOut(duration: 0.2), value: config.timing.quickTapEnabled)
        .animation(.easeInOut(duration: 0.2), value: showPerFinger)
        .animation(.easeInOut(duration: 0.15), value: config.showExpertTiming)
        .onAppear {
            showPerFinger = hasAnyPerKeyOffsets
            if showsHrmInsights {
                hrmObservability.startMonitoring()
            }
        }
    }

    // MARK: - Finger Slider Row

    private static let fingerEmoji: [TypingFeelMapping.FingerGroup: String] = [
        .pinky: "\u{1F91E}", // crossed fingers (smallest finger gesture)
        .ring: "\u{1F48D}", // ring
        .middle: "\u{1F595}", // middle finger
        .index: "\u{261D}\u{FE0F}" // index pointing up
    ]

    private var isTopRow: Bool {
        TypingFeelMapping.usesTopRow(config.enabledKeys)
    }

    private func fingerSliderRow(finger: TypingFeelMapping.FingerGroup) -> some View {
        let sensitivity = TypingFeelMapping.fingerSensitivity(for: finger, in: config.timing, topRow: isTopRow, usesTapWindow: usesTimedTapWindow)
        let isCustom = sensitivity == nil
        let displayValue = sensitivity ?? 0
        let emoji = Self.fingerEmoji[finger] ?? ""

        return HStack(spacing: 8) {
            Text("\(emoji) \(finger.displayName)")
                .font(.caption)
                .frame(width: 80, alignment: .trailing)

            if config.showExpertTiming {
                automationIntegerField(
                    placeholder: "",
                    value: Binding(
                        get: { displayValue },
                        set: {
                            TypingFeelMapping.applyFingerSensitivity($0, for: finger, to: &config.timing, topRow: isTopRow, usesTapWindow: usesTimedTapWindow)
                        }
                    ),
                    range: 0 ... 80,
                    accessibilityIdentifier: "home-row-mods-finger-\(finger.rawValue)-field",
                    accessibilityLabel: String(localized: "\(finger.displayName) finger sensitivity")
                )
            } else {
                Slider(
                    value: Binding(
                        get: { Double(displayValue) },
                        set: { newValue in
                            TypingFeelMapping.applyFingerSensitivity(Int(newValue), for: finger, to: &config.timing, topRow: isTopRow, usesTapWindow: usesTimedTapWindow)
                            debouncedUpdateConfig()
                        }
                    ),
                    in: 0 ... 80,
                    step: 5
                )
                .accessibilityIdentifier("home-row-mods-finger-\(finger.rawValue)-slider")
                .accessibilityLabel("\(finger.displayName) finger sensitivity")
                .accessibilityValue("\(displayValue) ms")
            }

            if isCustom {
                Text("Mixed")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(width: 50, alignment: .trailing)
            } else {
                Text(displayValue > 0 ? "+\(displayValue)ms" : "0ms")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 50, alignment: .trailing)
            }
        }
    }

    // MARK: - Per-Key Offset Fields (Expert, shown inside per-finger section)

    private var perKeyOffsetFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            if usesTimedTapWindow {
                Text("Per-key tap offsets (ms)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                ForEach(chunks(of: HomeRowModsConfig.allKeys, size: 4), id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(row, id: \.self) { key in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(key.uppercased())
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                automationIntegerField(
                                    placeholder: "0",
                                    value: Binding(
                                        get: { config.timing.tapOffsets[key] ?? 0 },
                                        set: { newValue in
                                            if newValue == 0 {
                                                config.timing.tapOffsets.removeValue(forKey: key)
                                            } else {
                                                config.timing.tapOffsets[key] = newValue
                                            }
                                        }
                                    ),
                                    range: -100 ... 200,
                                    accessibilityIdentifier: "home-row-mods-tap-offset-\(key)-field",
                                    accessibilityLabel: String(localized: "\(key.uppercased()) tap offset")
                                )
                            }
                        }
                        Spacer()
                    }
                }

                Divider()
            }

            Text("Per-key \(config.oppositeHandMode.decisionWindowLabel.lowercased()) offsets (ms)")
                .font(.subheadline)
                .foregroundColor(.secondary)

            ForEach(chunks(of: HomeRowModsConfig.allKeys, size: 4), id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(row, id: \.self) { key in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(key.uppercased())
                                .font(.caption)
                                .foregroundColor(.secondary)
                            automationIntegerField(
                                placeholder: "0",
                                value: Binding(
                                    get: { config.timing.holdOffsets[key] ?? 0 },
                                    set: { newValue in
                                        if newValue == 0 {
                                            config.timing.holdOffsets.removeValue(forKey: key)
                                        } else {
                                            config.timing.holdOffsets[key] = newValue
                                        }
                                    }
                                ),
                                range: -100 ... 200,
                                accessibilityIdentifier: "home-row-mods-hold-offset-\(key)-field",
                                accessibilityLabel: String(localized: "\(key.uppercased()) \(config.oppositeHandMode.decisionWindowLabel.lowercased()) offset")
                            )
                        }
                    }
                    Spacer()
                }
            }
        }
    }

    // MARK: - HRM Insights

    private var hrmInsightsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("HRM Insights")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                Spacer()

                Text(hrmObservability.availability.displayName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(hrmAvailabilityColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(hrmAvailabilityColor.opacity(0.12))
                    .clipShape(Capsule())
                    .accessibilityIdentifier("home-row-mods-hrm-availability-badge")
                    .accessibilityLabel("Home row mods telemetry availability")
                    .accessibilityValue(hrmObservability.availability.displayName)
            }

            Text("Live observability for home-row tap/hold decisions. Use calibration to preview conservative timing suggestions before applying.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("Start 60s Calibration") {
                    hrmObservability.startCalibration(durationSeconds: 60)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!hrmObservability.supportsHrmStats || hrmObservability.calibrationState == .running)
                .accessibilityIdentifier("home-row-mods-hrm-start-calibration-button")
                .accessibilityHint(hrmCalibrationButtonAccessibilityHint)

                Button("Refresh Stats") {
                    hrmObservability.refreshNow()
                }
                .buttonStyle(.bordered)
                .disabled(!hrmObservability.supportsHrmStats)
                .accessibilityIdentifier("home-row-mods-hrm-refresh-stats-button")
                .accessibilityHint(hrmRefreshButtonAccessibilityHint)
            }

            if !hrmObservability.supportsHrmStats {
                Text(hrmStatsUnavailableMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("home-row-mods-hrm-stats-unavailable")
            }

            if hrmObservability.calibrationState == .running {
                Text("Calibration running: \(hrmObservability.calibrationRemainingSeconds)s remaining")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("home-row-mods-hrm-calibration-running")
            } else if case let .failed(message) = hrmObservability.calibrationState {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("home-row-mods-hrm-calibration-error")
            }

            if let stats = hrmObservability.latestStats {
                hrmStatsSummary(stats)
            } else {
                Text("No HRM stats available yet. Trigger some typing activity, then refresh stats.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !hrmObservability.recentTraceEvents.isEmpty {
                liveTraceSection
            }

            // Calibration assumes timeout activates a hold. Opposite-hand expiry types a letter.
            if usesTimedTapWindow, !hrmObservability.recommendations.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recommendation Preview")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ForEach(hrmObservability.recommendations) { recommendation in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(recommendation.title)
                                .font(.caption.weight(.semibold))
                            Text(recommendation.details)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }

                    Button("Apply Suggestions") {
                        var updatedConfig = config
                        hrmObservability.applyRecommendations(to: &updatedConfig)
                        config = updatedConfig
                        updateConfig()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("home-row-mods-hrm-apply-suggestions-button")
                }
            }
        }
    }

    private func hrmStatsSummary(_ stats: KanataHrmStatsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                hrmMetricChip(title: String(localized: "Decisions"), value: "\(stats.decisionsTotal)")
                hrmMetricChip(title: String(localized: "Tap/Hold"), value: "\(stats.tapCount)/\(stats.holdCount)")
                hrmMetricChip(title: String(localized: "Avg Latency"), value: "\(Int(stats.avgDecideLatencyMs.rounded()))ms")
            }

            if !hrmObservability.topReasons.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Top Reasons")
                        .font(.caption.weight(.semibold))
                    ForEach(hrmObservability.topReasons) { reason in
                        Text("• \(reason.reason.displayName): \(reason.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !hrmObservability.perKeyBreakdown.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Per-Key Breakdown")
                        .font(.caption.weight(.semibold))
                    ForEach(hrmObservability.perKeyBreakdown) { breakdown in
                        Text(
                            "\(breakdown.key.uppercased()): \(breakdown.tapCount) tap / \(breakdown.holdCount) hold • \(breakdown.avgLatencyMs)ms avg"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Live Decision Stream

    private var liveTraceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Live Decision Stream")
                .font(.caption.weight(.semibold))

            VStack(alignment: .leading, spacing: 3) {
                ForEach(hrmObservability.recentTraceEvents.suffix(10).reversed()) { event in
                    HStack(spacing: 6) {
                        Text(event.key)
                            .font(.caption.monospaced())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 3))

                        Text(event.decision == .tap ? String(localized: "tap") : String(localized: "hold"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(event.decision == .tap ? .blue : .orange)
                            .frame(width: 28, alignment: .leading)

                        Text(event.shortExplanation)
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Text(event.latencyDisplay)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)

                        Text(event.formattedTimestamp)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .accessibilityIdentifier("home-row-mods-hrm-live-trace")
    }

    private func hrmMetricChip(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Helpers

    private var quickTapHelperText: String {
        if config.timing.quickTapTermMs == 0 {
            return String(localized: "No extra time added. Uses base tap window only.")
        }
        return String(localized: "Adds \(config.timing.quickTapTermMs)ms to the tap window during key rolls.")
    }

    private var usesTimedTapWindow: Bool {
        config.oppositeHandMode.usesTapWindow
    }

    private var decisionWindowHelp: String {
        switch config.oppositeHandMode {
        case .off: String(localized: "How long to hold a key before it becomes a modifier or activates a layer.")
        case .press: String(localized: "Press a key with the other hand within this time. Otherwise, KeyPath types the letter.")
        case .release: String(localized: "Press and release a key with the other hand within this time. Otherwise, KeyPath types the letter.")
        }
    }

    private var timingSliderAccessibilityValue: String {
        if usesTimedTapWindow {
            return String(localized: "tap window \(config.timing.tapWindow) ms, hold delay \(config.timing.holdDelay) ms")
        }
        return "\(config.oppositeHandMode.decisionWindowLabel) \(config.timing.holdDelay) ms"
    }

    private var hasNonDefaultTiming: Bool {
        config.timing != .default || config.showExpertTiming
    }

    private var hasAnyPerKeyOffsets: Bool {
        (usesTimedTapWindow && !config.timing.tapOffsets.isEmpty) || !config.timing.holdOffsets.isEmpty
    }

    private var hrmAvailabilityColor: Color {
        switch hrmObservability.availability {
        case .supported:
            .green
        case .traceOnly:
            .blue
        case .unsupported:
            .secondary
        case .disabledInRuntimeConfig:
            .orange
        case .unknown:
            .secondary
        }
    }

    private var hrmStatsUnavailableMessage: String {
        switch hrmObservability.availability {
        case .traceOnly:
            String(localized: "Live decisions are available, but stats and calibration require Kanata's hrm-stats capability.")
        case .unsupported:
            String(localized: "Stats and calibration are unavailable because this Kanata build does not advertise HRM telemetry.")
        case .unknown:
            String(localized: "Stats and calibration are unavailable until Kanata reports HRM telemetry support.")
        case .disabledInRuntimeConfig:
            String(localized: "Stats and calibration are unavailable because HRM telemetry is disabled in the active runtime config.")
        case .supported:
            ""
        }
    }

    private var hrmCalibrationButtonAccessibilityHint: String {
        if hrmObservability.calibrationState == .running {
            return String(localized: "Calibration is already running.")
        }
        if !hrmObservability.supportsHrmStats {
            return hrmStatsUnavailableMessage
        }
        return String(localized: "Starts a 60 second home row mods calibration.")
    }

    private var hrmRefreshButtonAccessibilityHint: String {
        if !hrmObservability.supportsHrmStats {
            return hrmStatsUnavailableMessage
        }
        return String(localized: "Refreshes home row mods statistics from Kanata.")
    }

    @ViewBuilder
    private func automationIntegerField(
        placeholder: String,
        value: Binding<Int>,
        range: ClosedRange<Int>? = nil,
        accessibilityIdentifier: String,
        accessibilityLabel: String
    ) -> some View {
        #if os(macOS)
            AccessibleIntegerField(
                placeholder: placeholder,
                value: value,
                range: range,
                accessibilityIdentifier: accessibilityIdentifier,
                accessibilityLabel: accessibilityLabel,
                onValueChanged: { _ in updateConfig() }
            )
            .frame(width: 70, height: 22)
        #else
            TextField(placeholder, value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
                .accessibilityIdentifier(accessibilityIdentifier)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue("\(value.wrappedValue) ms")
        #endif
    }

    private func updateConfig() {
        onConfigChanged(config)
    }

    private func debouncedUpdateConfig() {
        sliderDebounceTask?.cancel()
        sliderDebounceTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            updateConfig()
        }
    }
}

// MARK: - Private Helpers

private func chunks<T>(of array: [T], size: Int) -> [[T]] {
    stride(from: 0, to: array.count, by: size).map { start in
        Array(array[start ..< min(start + size, array.count)])
    }
}

private struct OppositeHandModeControl: View {
    let selection: OppositeHandMode
    let onSelection: (OppositeHandMode) -> Void

    private let modes: [OppositeHandMode] = [.off, .press, .release]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(modes, id: \.self) { mode in
                Button {
                    onSelection(mode)
                } label: {
                    Text(mode.displayName)
                        .font(.subheadline.weight(selection == mode ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selection == mode ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selection == mode ? Color.accentColor : Color.clear)
                )
                .accessibilityIdentifier("home-row-mods-opposite-hand-\(mode.rawValue)")
                .accessibilityLabel(mode.displayName)
                .accessibilityValue(selection == mode ? String(localized: "selected") : String(localized: "not selected"))
                .accessibilityAddTraits(selection == mode ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-row-mods-opposite-hand-picker")
        .accessibilityLabel("Opposite-hand activation mode")
        .accessibilityValue(selection.displayName)
    }
}
