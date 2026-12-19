import Foundation
import KeyPathCore

// MARK: - Health Check Result Types

/// Result of a service health check
struct ServiceHealthStatus: Sendable {
    let isHealthy: Bool
    let reason: String?
    let shouldRestart: Bool
    let timestamp: Date

    static func healthy() -> ServiceHealthStatus {
        ServiceHealthStatus(
            isHealthy: true,
            reason: nil,
            shouldRestart: false,
            timestamp: Date()
        )
    }

    static func unhealthy(reason: String, shouldRestart: Bool = true) -> ServiceHealthStatus {
        ServiceHealthStatus(
            isHealthy: false,
            reason: reason,
            shouldRestart: shouldRestart,
            timestamp: Date()
        )
    }
}

// MARK: - Process Status Type

/// Simple process status for health monitoring
struct ProcessHealthStatus: Sendable {
    let isRunning: Bool
    let pid: Int?
}

// MARK: - Implementation

/// Checks that the engine is running and answering. Device delivery requires separate evidence.
@MainActor
final class ServiceHealthMonitor {
    // MARK: - Configuration Constants

    private let maxTCPHealthCheckRetries = 3 // Retries for TCP health checks
    private let tcpRetryDelay: TimeInterval = 0.5 // Delay between TCP retry attempts

    // MARK: - State Tracking

    /// FIX #2: Shared TCP client for health checks to avoid creating new connections repeatedly
    private var healthCheckClient: KanataTCPClient?
    private let engineHealthProbe: (@MainActor () async -> Bool)?

    /// Track EventListener heartbeat to avoid redundant TCP connections
    private var lastHeartbeatTime: Date?
    private var heartbeatObserver: NotificationCenter.ObservationToken?
    private let heartbeatFreshnessThreshold: TimeInterval = 5.0

    // MARK: - Initialization

    init(
        notificationCenter: NotificationCenter = .default,
        engineHealthProbe: (@MainActor () async -> Bool)? = nil
    ) {
        self.engineHealthProbe = engineHealthProbe
        heartbeatObserver = notificationCenter.addObserver(for: KanataHeartbeat.self) { [weak self] _ in
            self?.lastHeartbeatTime = Date()
        }
        AppLogger.shared.info("[HealthMonitor] Initialized")
    }

    // MARK: - Health Checking

    func checkServiceHealth(processStatus: ProcessHealthStatus) async -> ServiceHealthStatus {
        AppLogger.shared.debug("[HealthMonitor] Checking service health...")

        // First check: Verify process is actually running
        guard processStatus.isRunning else {
            AppLogger.shared.warnUnlessQuietTest("[HealthMonitor] Process not running")
            return ServiceHealthStatus.unhealthy(reason: "Process not running", shouldRestart: true)
        }

        AppLogger.shared.debug(
            "[HealthMonitor] Process running with PID: \(processStatus.pid?.description ?? "unknown")"
        )

        // Second check: Try TCP health check with retries
        let tcpHealthy = await performTCPHealthCheck()

        if tcpHealthy {
            AppLogger.shared.debug("[HealthMonitor] Service is healthy")
            return ServiceHealthStatus.healthy()
        }
        AppLogger.shared.warn("[HealthMonitor] Service unhealthy - TCP check failed")
        return ServiceHealthStatus.unhealthy(reason: "TCP health check failed", shouldRestart: true)
    }

    /// Perform TCP health check with retry logic
    private func performTCPHealthCheck() async -> Bool {
        // Fast path: if EventListener recently received data, TCP is healthy.
        // This avoids opening a redundant TCP connection that can disrupt EventListener's stream.
        if let lastBeat = lastHeartbeatTime,
           Date().timeIntervalSince(lastBeat) < heartbeatFreshnessThreshold
        {
            AppLogger.shared.debug("[HealthMonitor] TCP healthy (recent EventListener heartbeat)")
            return true
        }

        if let engineHealthProbe { return await engineHealthProbe() }

        // Slow path: no recent heartbeat, fall back to direct TCP check
        // (e.g., during startup before EventListener connects)

        // FIX #2: Use shared client instead of creating new one for each health check
        // This avoids creating hundreds of TCP connections over app lifetime
        if healthCheckClient == nil {
            AppLogger.shared.debug("[HealthMonitor] Creating shared TCP health check client")
            healthCheckClient = KanataTCPClient(timeout: 3.0)
        }

        guard let client = healthCheckClient else {
            AppLogger.shared.error("[HealthMonitor] Failed to create TCP client")
            return false
        }

        var isHealthy = false

        for attempt in 1 ... maxTCPHealthCheckRetries {
            AppLogger.shared.debug(
                "[HealthMonitor] TCP health check attempt \(attempt)/\(maxTCPHealthCheckRetries)"
            )

            isHealthy = await client.checkServerStatus()

            if isHealthy {
                break
            }

            // Brief pause between retries
            if attempt < maxTCPHealthCheckRetries {
                try? await Task.sleep(for: .seconds(tcpRetryDelay))
            }
        }

        if isHealthy {
            AppLogger.shared.debug("[HealthMonitor] TCP health check passed")
        } else {
            AppLogger.shared.warn(
                "[HealthMonitor] TCP health check failed after \(maxTCPHealthCheckRetries) attempts"
            )
        }

        return isHealthy
    }
}
