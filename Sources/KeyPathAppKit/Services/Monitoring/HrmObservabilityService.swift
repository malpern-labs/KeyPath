import Foundation
import KeyPathCore
import KeyPathRulesCore
import Observation

/// Session-scoped HRM telemetry aggregation and conservative tuning guidance.
@Observable
@MainActor
final class HrmObservabilityService {
    static let shared = HrmObservabilityService()

    enum AvailabilityState: String, Sendable {
        case unknown
        case supported
        case traceOnly
        case unsupported
        case disabledInRuntimeConfig

        var displayName: String {
            switch self {
            case .unknown: String(localized: "Unknown")
            case .supported: String(localized: "Supported")
            case .traceOnly: String(localized: "Trace only")
            case .unsupported: String(localized: "Unsupported")
            case .disabledInRuntimeConfig: String(localized: "Disabled in runtime config")
            }
        }
    }

    struct ReasonSummary: Identifiable, Equatable, Sendable {
        let reason: KanataHrmDecisionReason
        let count: Int

        var id: String {
            reason.rawValue
        }
    }

    struct KeyBreakdown: Identifiable, Equatable, Sendable {
        let key: String
        let decisions: Int
        let tapCount: Int
        let holdCount: Int
        let avgLatencyMs: Int?
        let topReason: KanataHrmDecisionReason?

        var id: String {
            key
        }
    }

    private(set) var availability: AvailabilityState = .unknown
    private(set) var advertisedCapabilities: Set<String> = []
    private(set) var latestStats: KanataHrmStatsSnapshot?
    private(set) var recentTraceEvents: [KanataHrmTraceEvent] = []
    private(set) var topReasons: [ReasonSummary] = []
    private(set) var perKeyBreakdown: [KeyBreakdown] = []
    var supportsHrmStats: Bool {
        advertisedCapabilities.contains("hrm-stats")
    }

    var supportsHrmTrace: Bool {
        advertisedCapabilities.contains("hrm-trace")
    }

    @ObservationIgnored private var capabilitiesObserver: NotificationCenter.ObservationToken?
    @ObservationIgnored private var traceObserver: NotificationCenter.ObservationToken?
    @ObservationIgnored private var holdObserver: NotificationCenter.ObservationToken?
    @ObservationIgnored private var tapObserver: NotificationCenter.ObservationToken?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var isMonitoring = false
    @ObservationIgnored private var statsPollTask: Task<Void, Never>?
    @ObservationIgnored private var breakdownRebuildTask: Task<Void, Never>?
    @ObservationIgnored private var statsConsecutiveFailureCount = 0
    @ObservationIgnored private var didLogTraceTruncation = false

    private let maxTraceEvents = 1000
    private let statsPollInterval: Duration = .seconds(5)
    private let maxStatsPollInterval: Duration = .seconds(60)
    private let traceBreakdownDebounce: Duration = .milliseconds(100)

    private init(
        notificationCenter: NotificationCenter = NotificationObserverManager.defaultCenter,
        now: @escaping () -> Date = Date.init
    ) {
        self.notificationCenter = notificationCenter
        self.now = now
        setupObservers()
    }

    #if DEBUG
        static func makeTestInstance(
            notificationCenter: NotificationCenter = NotificationCenter(),
            now: @escaping () -> Date = Date.init
        ) -> HrmObservabilityService {
            HrmObservabilityService(notificationCenter: notificationCenter, now: now)
        }

        func _testSetLatestStats(_ stats: KanataHrmStatsSnapshot?) {
            latestStats = stats
            topReasons = stats.map { buildTopReasons(from: $0.reasonCounts) } ?? []
        }

        func _testSetRecentTraceEvents(_ traces: [KanataHrmTraceEvent]) {
            recentTraceEvents = traces
            perKeyBreakdown = buildPerKeyBreakdown(from: traces)
        }

        func _testSetAvailability(_ value: AvailabilityState) {
            availability = value
        }

        func _testSetAdvertisedCapabilities(_ values: Set<String>) {
            advertisedCapabilities = values
        }
    #endif

    deinit {
        statsPollTask?.cancel()
        breakdownRebuildTask?.cancel()
    }

    func startMonitoring() {
        if isMonitoring, statsPollTask != nil { return }

        isMonitoring = true
        restartStatsPolling()
    }

    func stopMonitoring() {
        statsPollTask?.cancel()
        statsPollTask = nil
        breakdownRebuildTask?.cancel()
        breakdownRebuildTask = nil
        statsConsecutiveFailureCount = 0
        isMonitoring = false
    }

    func refreshNow() {
        guard isMonitoring else { return }
        Task { [weak self] in
            guard let self else { return }
            await refreshStats()
        }
    }

    private func setupObservers() {
        capabilitiesObserver = notificationCenter.addObserver(for: KanataCapabilitiesUpdate.self) { [weak self] update in
            Task { @MainActor [weak self] in
                self?.handleCapabilities(update.capabilities)
            }
        }

        traceObserver = notificationCenter.addObserver(for: KanataHrmTraceEvent.self) { [weak self] trace in
            Task { @MainActor [weak self] in
                self?.ingestTrace(trace)
            }
        }

        // Bridge HoldActivated/TapActivated events (with reason) into the trace pipeline.
        // This provides data even without the dedicated HrmTrace message type.
        holdObserver = notificationCenter.addObserver(for: KanataHoldActivation.self) { [weak self] activation in
            self?.observeActivation(key: activation.key, decision: .hold, reason: activation.reason)
        }

        tapObserver = notificationCenter.addObserver(for: KanataTapActivation.self) { [weak self] activation in
            self?.observeActivation(key: activation.key, decision: .tap, reason: activation.reason)
        }
    }

    private func observeActivation(key: String, decision: KanataHrmDecision, reason rawReason: String?) {
        guard let rawReason else { return }
        guard let reason = KanataHrmDecisionReason(rawValue: rawReason) else {
            AppLogger.shared.debug("📈 [HRM] Unrecognized \(decision.rawValue) reason: \(rawReason)")
            return
        }
        Task { @MainActor [weak self] in
            self?.ingestActivationEvent(key: key, decision: decision, reason: reason)
        }
    }

    private func restartStatsPolling() {
        statsPollTask?.cancel()
        statsPollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await refreshStats()
                if Task.isCancelled { return }
                try? await Task.sleep(for: currentStatsPollInterval())
            }
        }
    }

    private func currentStatsPollInterval() -> Duration {
        switch statsConsecutiveFailureCount {
        case ..<1:
            statsPollInterval
        case 1:
            .seconds(10)
        case 2:
            .seconds(30)
        default:
            maxStatsPollInterval
        }
    }

    private func handleCapabilities(_ rawCapabilities: [String]) {
        let normalized = Set(KanataEventListener.normalizedCapabilities(rawCapabilities))
        var nextCapabilities = normalized
        // Treat hrm-stats as sticky once observed; reconnect/reload capability
        // events can be trace-only even though stats remain available.
        if advertisedCapabilities.contains("hrm-stats"),
           normalized.contains("hrm-trace"),
           !normalized.contains("hrm-stats")
        {
            nextCapabilities.insert("hrm-stats")
        }
        advertisedCapabilities = nextCapabilities

        if nextCapabilities.contains("hrm-stats") {
            if availability == .unknown || availability == .unsupported || availability == .traceOnly {
                availability = .supported
            }
        } else if nextCapabilities.contains("hrm-trace") {
            if availability == .unknown || availability == .unsupported {
                availability = .traceOnly
            }
        } else {
            if availability != .disabledInRuntimeConfig {
                availability = .unsupported
                latestStats = nil
                topReasons = []
                perKeyBreakdown = []
            }
        }
    }

    private func ingestActivationEvent(key: String, decision: KanataHrmDecision, reason: KanataHrmDecisionReason) {
        ingestTrace(KanataHrmTraceEvent(key: key, decision: decision, reason: reason))
    }

    private func ingestTrace(_ trace: KanataHrmTraceEvent) {
        let event = KanataHrmTraceEvent(
            schemaVersion: trace.schemaVersion,
            key: trace.key.lowercased(),
            decision: trace.decision,
            reason: trace.reason,
            decideLatencyMs: trace.decideLatencyMs,
            nextKey: trace.nextKey,
            nextKeyHand: trace.nextKeyHand,
            timestamp: now()
        )
        recentTraceEvents.append(event)
        if recentTraceEvents.count > maxTraceEvents {
            recentTraceEvents.removeFirst(recentTraceEvents.count - maxTraceEvents)
            if !didLogTraceTruncation {
                AppLogger.shared.debug("📈 [HRM] Trace buffer capped at \(maxTraceEvents) events; older entries will be dropped")
                didLogTraceTruncation = true
            }
        }
        schedulePerKeyBreakdownRebuild()

        // Receiving reason data proves the build supports HRM trace telemetry,
        // even if capabilities didn't advertise hrm-trace yet.
        if availability == .unknown || availability == .unsupported || availability == .traceOnly {
            availability = supportsHrmStats ? .supported : .traceOnly
        }
    }

    private func schedulePerKeyBreakdownRebuild() {
        breakdownRebuildTask?.cancel()
        breakdownRebuildTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: traceBreakdownDebounce)
            guard !Task.isCancelled else { return }
            perKeyBreakdown = buildPerKeyBreakdown(from: recentTraceEvents)
            // Stats-based topReasons take priority over trace-based ones because
            // stats cover the full session while traces are capped at maxTraceEvents.
            // If stats polling lapses, topReasons stays from the last successful poll
            // rather than switching to the partial trace view.
            if latestStats == nil {
                topReasons = buildTopReasonsFromTraces(recentTraceEvents)
            }
        }
    }

    private func refreshStats() async {
        guard supportsHrmStats else { return }
        guard isMonitoring else { return }

        let client = KanataTCPClient(timeout: 2.0)
        defer { Task { await client.cancelInflightAndCloseConnection() } }

        do {
            let stats = try await client.requestHrmStats()
            latestStats = stats
            topReasons = buildTopReasons(from: stats.reasonCounts)
            statsConsecutiveFailureCount = 0
            if availability != .supported {
                availability = .supported
            }
            postStatsUpdated(stats)
        } catch {
            statsConsecutiveFailureCount += 1
            if supportsHrmStats, isLikelyRuntimeDisabled(error) {
                availability = .disabledInRuntimeConfig
            }
            if statsConsecutiveFailureCount >= 3 {
                AppLogger.shared.warn(
                    "📈 [HRM] Failed to refresh stats (\(statsConsecutiveFailureCount) consecutive): \(error.localizedDescription)"
                )
            } else {
                AppLogger.shared.debug("📈 [HRM] Failed to refresh stats: \(error.localizedDescription)")
            }
        }
    }

    private func postStatsUpdated(_ stats: KanataHrmStatsSnapshot) {
        notificationCenter.post(
            name: .kanataHrmStatsUpdated,
            object: nil,
            userInfo: [
                "decisionsTotal": stats.decisionsTotal,
                "tapCount": stats.tapCount,
                "holdCount": stats.holdCount,
                "avgDecideLatencyMs": stats.avgDecideLatencyMs
            ]
        )
    }

    /// Top 3 reasons by frequency, for a compact summary in the HRM insights panel.
    private func buildTopReasons(from counts: KanataHrmReasonCounts) -> [ReasonSummary] {
        Array(KanataHrmDecisionReason.allCases
            .map { ReasonSummary(reason: $0, count: counts.count(for: $0)) }
            .filter { $0.count > 0 }
            .sorted { lhs, rhs in
                if lhs.count == rhs.count {
                    return lhs.reason.displayName < rhs.reason.displayName
                }
                return lhs.count > rhs.count
            }
            .prefix(3))
    }

    private func buildTopReasonsFromTraces(_ traces: [KanataHrmTraceEvent]) -> [ReasonSummary] {
        var counts: [KanataHrmDecisionReason: Int] = [:]
        for trace in traces {
            counts[trace.reason, default: 0] += 1
        }
        return Array(counts
            .map { ReasonSummary(reason: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count == rhs.count {
                    return lhs.reason.displayName < rhs.reason.displayName
                }
                return lhs.count > rhs.count
            }
            .prefix(3))
    }

    private func buildPerKeyBreakdown(from traces: [KanataHrmTraceEvent]) -> [KeyBreakdown] {
        let trackedKeys = Set(HomeRowModsConfig.allKeys)
        var grouped: [String: [KanataHrmTraceEvent]] = [:]
        for trace in traces where trackedKeys.contains(trace.key.lowercased()) {
            grouped[trace.key.lowercased(), default: []].append(trace)
        }

        return HomeRowModsConfig.allKeys.compactMap { key in
            guard let events = grouped[key], !events.isEmpty else { return nil }

            let tapCount = events.reduce(into: 0) { partialResult, event in
                if event.decision == .tap {
                    partialResult += 1
                }
            }
            let holdCount = events.count - tapCount
            let latencies = events.compactMap(\.decideLatencyMs)
            let average = latencies.isEmpty ? nil : Int(Double(latencies.reduce(0, +)) / Double(latencies.count))

            let topReason = Dictionary(grouping: events, by: \.reason)
                .max { lhs, rhs in
                    if lhs.value.count == rhs.value.count {
                        return lhs.key.displayName > rhs.key.displayName
                    }
                    return lhs.value.count < rhs.value.count
                }?
                .key

            return KeyBreakdown(
                key: key,
                decisions: events.count,
                tapCount: tapCount,
                holdCount: holdCount,
                avgLatencyMs: average,
                topReason: topReason
            )
        }
    }

    private func isLikelyRuntimeDisabled(_ error: Error) -> Bool {
        let message = String(describing: error).lowercased()
        return message.contains("disabled") || message.contains("not enabled")
    }
}
