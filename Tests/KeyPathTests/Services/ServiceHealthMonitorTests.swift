import Foundation
@testable import KeyPathAppKit
@preconcurrency import XCTest

@MainActor
class ServiceHealthMonitorTests: XCTestCase {
    var monitor: ServiceHealthMonitor!

    override func setUp() async throws {
        try await super.setUp()
        monitor = ServiceHealthMonitor(notificationCenter: NotificationCenter(), engineHealthProbe: { true })
    }

    override func tearDown() async throws {
        monitor = nil
        try await super.tearDown()
    }

    // MARK: - Health Check Tests

    func testCheckServiceHealth_ProcessNotRunning() async {
        let status = ProcessHealthStatus(isRunning: false, pid: nil)
        let healthStatus = await monitor.checkServiceHealth(processStatus: status)

        XCTAssertFalse(healthStatus.isHealthy, "Should be unhealthy when process not running")
        XCTAssertTrue(healthStatus.shouldRestart, "Should recommend restart")
        XCTAssertEqual(healthStatus.reason, "Process not running")
    }

    func testCheckServiceHealth_ProcessRunning() async {
        let status = ProcessHealthStatus(isRunning: true, pid: 1234)
        let healthStatus = await monitor.checkServiceHealth(processStatus: status)

        XCTAssertTrue(healthStatus.isHealthy)
        XCTAssertFalse(healthStatus.shouldRestart)
    }

    func testCheckServiceHealth_ProcessRunningButEngineUnavailable() async {
        let monitor = ServiceHealthMonitor(notificationCenter: NotificationCenter(), engineHealthProbe: { false })
        let status = ProcessHealthStatus(isRunning: true, pid: 1234)
        let healthStatus = await monitor.checkServiceHealth(processStatus: status)

        XCTAssertFalse(healthStatus.isHealthy)
        XCTAssertTrue(healthStatus.shouldRestart)
        XCTAssertEqual(healthStatus.reason, "TCP health check failed")
    }
}
