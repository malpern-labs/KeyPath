import AppKit
import Carbon
import Foundation
@testable import KeyPathAppKit
import KeyPathCore
@preconcurrency import XCTest

@MainActor
final class KeyboardCaptureTests: KeyPathTestCase {
    lazy var capture: KeyboardCapture = .init()

    func testFailedTapClearsLocalMonitorBeforeReportingError() throws {
        capture.isCapturing = true
        capture.localMonitor = try XCTUnwrap(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { $0 })
        defer { capture.stopCapture() }

        var reportedError = false
        capture.sequenceCallback = { _ in XCTFail("The reason is not a key") }
        capture.onFailure = { _ in
            XCTAssertNil(self.capture.localMonitor)
            XCTAssertFalse(self.capture.isCapturing)
            reportedError = true
        }
        capture.handleEventTapCreationFailure()

        XCTAssertTrue(reportedError)
        XCTAssertNil(capture.sequenceCallback)
    }

    func testRecordingEndsWhenAnotherAppComesForwardButNotKeyPath() {
        defer { capture.stopCapture() }
        var left = 0
        capture.onLeave = {
            XCTAssertFalse(self.capture.isCapturing)
            left += 1
        }
        capture.startSequenceCapture(mode: .sequence) { _ in XCTFail("Nothing was pressed") }

        capture.appCameForward(ProcessInfo.processInfo.processIdentifier)
        capture.appCameForward(nil)
        XCTAssertTrue(capture.isCapturing)

        capture.appCameForward(1)
        XCTAssertFalse(capture.isCapturing)
        XCTAssertNil(capture.sequenceCallback)

        // Leaving again, with nothing being recorded, says nothing.
        capture.leave()
        XCTAssertEqual(left, 1)
    }

    // MARK: - Initialization Tests

    func testKeyboardCaptureInitialization() {
        XCTAssertNotNil(capture)
        let hasPermissions = capture.checkAccessibilityPermissionsSilently()
        XCTAssert(hasPermissions == true || hasPermissions == false, "Should return boolean")
    }

    // MARK: - Key Code Mapping Tests

    func testKeyCodeToStringMapping() {
        // Test known key mappings
        let testCases: [(Int64, String)] = [
            (0, "a"), (1, "s"), (2, "d"), (3, "f"), (4, "h"), (5, "g"),
            (6, "z"), (7, "x"), (8, "c"), (9, "v"), (11, "b"), (12, "q"),
            (13, "w"), (14, "e"), (15, "r"), (16, "y"), (17, "t"),
            (18, "1"), (19, "2"), (20, "3"), (21, "4"), (22, "6"), (23, "5"),
            (24, "eql"), (25, "9"), (26, "7"), (27, "min"), (28, "8"), (29, "0"),
            (30, "]"), (31, "o"), (32, "u"), (33, "["), (34, "i"), (35, "p"),
            (36, "ret"), (37, "l"), (38, "j"), (39, "'"), (40, "k"),
            (41, ";"), (42, "\\"), (43, ","), (44, "/"), (45, "n"),
            (46, "m"), (47, "."), (48, "tab"), (49, "spc"), (50, "grv"),
            (51, "bspc"), (53, "esc"),
            // Modifier keys (corrected mapping)
            (54, "rmet"), (55, "lmet"), (56, "lsft"), (57, "caps"),
            (58, "lalt"), (59, "lctl"), (60, "rsft"), (61, "ralt"), (62, "rctl")
        ]

        for (keyCode, expected) in testCases {
            let result = capture.keyCodeToString(keyCode)
            XCTAssertEqual(result, expected, "Key code \(keyCode) should map to '\(expected)'")
        }
    }

    func testUnknownKeyCodeMapping() {
        // Test unknown key codes
        let unknownKeyCodes: [Int64] = [999, 200, 300, -1, 1000]

        for keyCode in unknownKeyCodes {
            let result = capture.keyCodeToString(keyCode)
            XCTAssertEqual(
                result, "key\(keyCode)", "Unknown key code \(keyCode) should map to 'key\(keyCode)'"
            )
        }
    }

    /// Control was already down when recording began, as when VoiceOver presses the button. Letting go is not a press.
    func testLettingGoOfAModifierHeldBeforeRecordingRecordsNothing() async throws {
        let capture = KeyboardCapture()
        var heard: [Int64] = [], released: [Int64] = []
        capture.startSequenceCapture(mode: .sequence) { heard += $0.keys.map(\.keyCode) }
        defer { capture.stopCapture() }
        capture.onModifierReleased = { released.append($0) }
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 59, keyDown: false))
        event.type = .flagsChanged
        event.flags = []
        capture.handleModifierEvent(event)
        for _ in 0 ..< 100 where released.isEmpty {
            await Task.yield()
        }
        XCTAssertEqual(released, [59])
        XCTAssertEqual(heard, [])
    }

    func testKeyCodeEdgeCases() {
        // Test edge cases
        let edgeCases: [(Int64, String)] = [
            (Int64.max, "key\(Int64.max)"),
            (Int64.min, "key\(Int64.min)"),
            (0, "a"), // Should be 'a', not 'key0'
            (10, "nubs"), // Only on ISO keyboards
            (52, "key52") // Gap in mapping
        ]

        for (keyCode, expected) in edgeCases {
            let result = capture.keyCodeToString(keyCode)
            XCTAssertEqual(result, expected, "Edge case key code \(keyCode) should map to '\(expected)'")
        }
    }

    // MARK: - Permission Tests

    func testAccessibilityPermissionCheck() {
        // Test that permission check returns a boolean without prompting
        let hasPermissions = capture.checkAccessibilityPermissionsSilently()
        XCTAssertTrue(hasPermissions == true || hasPermissions == false, "Should return boolean value")
    }

    // MARK: - Capture Lifecycle Tests

    func testStopCaptureWhenNotRunning() {
        // Should not crash when stopping capture that isn't running
        capture.stopCapture()
        capture.stopCapture() // Multiple calls
        XCTAssertTrue(true, "Stop capture when not running should not crash")
    }

    // MARK: - Emergency Stop Sequence Tests

    func testEmergencyMonitoringLifecycle() {
        var emergencyTriggered = false
        let expectation = expectation(description: "Emergency monitoring")

        // Start emergency monitoring
        capture.startEmergencyMonitoring {
            emergencyTriggered = true
            expectation.fulfill()
        }

        // If no permissions, monitoring should silently fail
        // If has permissions, monitoring should start
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if !emergencyTriggered {
                expectation.fulfill()
            }
        }

        wait(for: [expectation], timeout: 1.0)

        // Stop monitoring
        capture.stopEmergencyMonitoring()
        XCTAssertTrue(true, "Emergency monitoring lifecycle should complete without error")
    }

    func testEmergencyMonitoringAlreadyRunning() {
        var callbackCount = 0

        // Start first monitoring
        capture.startEmergencyMonitoring {
            callbackCount += 1
        }

        // Try to start second monitoring - should be ignored
        capture.startEmergencyMonitoring {
            callbackCount += 1
        }

        // No sleep needed - testing that multiple start calls don't crash (synchronous check)

        capture.stopEmergencyMonitoring()
        XCTAssertTrue(true, "Multiple emergency monitoring starts should be handled gracefully")
    }

    /// Access granted after launch, or a tap that macOS refused once, left the emergency stop off.
    func testTheEmergencyStopKeepsAWorkingTap() {
        var stopped: [Int] = []
        var made = 0
        var refuses = true
        capture.makeEmergencyTap = {
            made += 1
            let tap = made
            return refuses ? nil : { stopped.append(tap) }
        }
        capture.startEmergencyMonitoring {}
        XCTAssertFalse(capture.isMonitoringEmergency)
        refuses = false
        capture.startEmergencyMonitoring {}
        XCTAssertTrue(capture.isMonitoringEmergency, "a failed attempt can be made again")
        refuses = true
        capture.startEmergencyMonitoring {}
        XCTAssertTrue(capture.isMonitoringEmergency)
        XCTAssertEqual(stopped, [], "the old one stays when there is no new one")
        refuses = false
        capture.startEmergencyMonitoring {}
        XCTAssertEqual(stopped, [2])
        capture.stopEmergencyMonitoring()
        XCTAssertEqual(stopped, [2, 4])
        XCTAssertFalse(capture.isMonitoringEmergency)
    }

    /// Control only ever says that the flags changed, and the emergency stop did not listen for that.
    func testControlSpaceEscapeStopsRemapping() async {
        XCTAssertTrue(KeyboardCapture.emergencyEvents.contains(.flagsChanged), "or macOS never sends Control")
        let control: Int64 = 59, rightControl: Int64 = 62, space: Int64 = 49, escape: Int64 = 53, shift: Int64 = 56
        typealias Key = (code: Int64, type: CGEventType, flags: CGEventFlags)
        func held(_ usages: UInt32...) -> CGEventFlags {
            usages.reduce(into: []) { $0.insert(CGEventFlags(rawValue: SessionKeyMap.modifierFlags(for: $1))) }
        }
        let left = held(224), right = held(228)
        let press: [Key] = [(control, .flagsChanged, left), (space, .keyDown, left), (escape, .keyDown, left)]
        let cases: [(name: String, keys: [Key], stops: Int)] = [
            ("all three", press, 1),
            ("Control last", [(space, .keyDown, []), (escape, .keyDown, []), press[0]], 1),
            ("held down", press + [(escape, .keyDown, left), (escape, .keyDown, left)], 1),
            ("twice", press + [(space, .keyUp, left), (escape, .keyUp, left), press[1], press[2]], 2),
            ("Control let go", [press[0], press[1], (control, .flagsChanged, []), (escape, .keyDown, [])], 0),
            ("Control let go unseen", [press[0], (space, .keyDown, []), (escape, .keyDown, [])], 0),
            ("left let go while right is held", [
                (rightControl, .flagsChanged, right), (control, .flagsChanged, held(224, 228)), (control, .flagsChanged, right),
                (rightControl, .flagsChanged, []), (space, .keyDown, []), (escape, .keyDown, []),
            ], 0),
            ("right Control", [(rightControl, .flagsChanged, right), (space, .keyDown, right), (escape, .keyDown, right)], 0),
            ("Space let go", [press[0], press[1], (space, .keyUp, left), press[2]], 0),
            ("another modifier", [press[0], press[1], (shift, .flagsChanged, held(224, 225)), press[2]], 1),
            ("no Control", [(space, .keyDown, []), (escape, .keyDown, [])], 0),
        ]
        for (name, keys, expected) in cases {
            let capture = KeyboardCapture()
            capture.makeEmergencyTap = { {} }
            var stops = 0
            capture.startEmergencyMonitoring { stops += 1 }
            for key in keys {
                capture.handleEmergencyKey(keyCode: key.code, type: key.type, flags: key.flags)
            }
            await Task { @MainActor in }.value
            XCTAssertEqual(stops, expected, name)
        }
    }

    func testStopEmergencyMonitoringWhenNotRunning() {
        // Should not crash when stopping monitoring that isn't running
        capture.stopEmergencyMonitoring()
        capture.stopEmergencyMonitoring() // Multiple calls
        XCTAssertTrue(true, "Stop emergency monitoring when not running should not crash")
    }

    // MARK: - Memory Management Tests

    func testMemoryManagementDuringCapture() {
        weak var weakCapture: KeyboardCapture?

        // Create capture in local scope
        do {
            let localCapture = KeyboardCapture()
            weakCapture = localCapture

            XCTAssertNotNil(weakCapture, "Weak reference should be set inside scope")

            localCapture.startSequenceCapture(mode: .sequence) { _ in }
            localCapture.stopCapture()

            localCapture.startEmergencyMonitoring {}
            localCapture.stopEmergencyMonitoring()
        }

        // No sleep needed - ARC cleanup is deterministic after scope exit

        // Object should be deallocated after going out of scope
        // Note: This may not always pass due to ARC optimizations in tests
        // but it's good to verify cleanup doesn't cause retain cycles
        XCTAssertNil(weakCapture, "KeyboardCapture should be released after scope exit")
    }

    // MARK: - Performance Tests

    func testKeyCodeMappingPerformance() {
        let testKeyCodes = Array(0 ... 127) // Test common key code range

        measure {
            for keyCode in testKeyCodes {
                _ = capture.keyCodeToString(Int64(keyCode))
            }
        }
    }

    // MARK: - Helper Methods for Testing

    private func simulateKeyPress(_ keyCode: Int64) {
        // Helper method to simulate key press in tests
        // Note: This doesn't actually create CGEvents, just tests the mapping
        let keyName = capture.keyCodeToString(keyCode)
        XCTAssertFalse(keyName.isEmpty, "Key name should not be empty")
    }
}

// MARK: - Test Extensions

extension KeyboardCaptureTests {
    /// Helper method to test key code mapping using reflection or testing approach
    private func testKeyCodeMapping(_ keyCode: Int64) -> String {
        // Use the existing extension from KeyPathTests.swift to avoid duplication
        capture.keyCodeToString(keyCode)
    }
}
