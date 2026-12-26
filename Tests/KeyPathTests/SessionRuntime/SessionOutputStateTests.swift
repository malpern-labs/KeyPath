@testable import KeyPathAppKit
import KeyPathCore
import XCTest

final class SessionOutputStateTests: XCTestCase {
    func testPhysicalShiftsTriggerOncePerBothDownEpisodeInEitherOrder() {
        for (first, second): (UInt16, UInt16) in [(56, 60), (60, 56)] {
            var trigger = SessionPhysicalShiftTrigger()
            let firstFlag = SessionKeyMap.deviceModifierFlag(for: first == 56 ? 225 : 229)
            let secondFlag = SessionKeyMap.deviceModifierFlag(for: second == 56 ? 225 : 229)
            XCTAssertFalse(trigger.receive(keyCode: first, isFlagsChanged: true, flags: firstFlag))
            XCTAssertTrue(trigger.receive(keyCode: second, isFlagsChanged: true, flags: firstFlag | secondFlag))
            XCTAssertFalse(trigger.receive(keyCode: second, isFlagsChanged: true, flags: firstFlag | secondFlag))
            XCTAssertFalse(trigger.receive(keyCode: first, isFlagsChanged: true, flags: secondFlag))
            XCTAssertTrue(trigger.receive(keyCode: first, isFlagsChanged: true, flags: firstFlag | secondFlag))
            XCTAssertFalse(trigger.receive(keyCode: first, isFlagsChanged: true, flags: 0))
            XCTAssertFalse(trigger.receive(keyCode: second, isFlagsChanged: true, flags: 0))
        }
    }

    func testMissedPhysicalShiftReleaseDoesNotTurnOppositeSideAloneIntoTrigger() {
        for (first, second): (UInt16, UInt16) in [(56, 60), (60, 56)] {
            var trigger = SessionPhysicalShiftTrigger()
            let firstFlag = SessionKeyMap.deviceModifierFlag(for: first == 56 ? 225 : 229)
            let secondFlag = SessionKeyMap.deviceModifierFlag(for: second == 56 ? 225 : 229)
            XCTAssertFalse(trigger.receive(keyCode: first, isFlagsChanged: true, flags: firstFlag))
            // The first keyboard disconnects, so its release never arrives.
            XCTAssertFalse(trigger.receive(keyCode: second, isFlagsChanged: true, flags: secondFlag))
            XCTAssertFalse(trigger.receive(keyCode: second, isFlagsChanged: true, flags: 0))
            // Seeing the other side's flag still cannot establish its press.
            XCTAssertFalse(trigger.receive(keyCode: first, isFlagsChanged: true, flags: firstFlag | secondFlag))
            XCTAssertTrue(trigger.receive(keyCode: second, isFlagsChanged: true, flags: firstFlag | secondFlag))
        }
    }

    func testHomeRowAndAggregateShiftCannotEstablishPhysicalPresses() {
        var trigger = SessionPhysicalShiftTrigger()
        let both = SessionKeyMap.deviceModifierFlag(for: 225) | SessionKeyMap.deviceModifierFlag(for: 229)
        XCTAssertFalse(trigger.receive(keyCode: 2, isFlagsChanged: false, flags: both))
        XCTAssertFalse(trigger.receive(keyCode: 40, isFlagsChanged: true, flags: both))
        XCTAssertFalse(trigger.receive(keyCode: 56, isFlagsChanged: false, flags: both))
        XCTAssertFalse(trigger.receive(keyCode: 56, isFlagsChanged: true, flags: 1 << 17))
        // A right press cannot infer a left press that predated the worker.
        XCTAssertFalse(trigger.receive(keyCode: 60, isFlagsChanged: true, flags: both))
        XCTAssertTrue(trigger.receive(keyCode: 56, isFlagsChanged: true, flags: both))
    }

    func testFunctionKeyFlagDoesNotBecomePhysicalFnOnRemappedLetter() {
        var state = SessionPhysicalModifierState()
        let function: UInt64 = 1 << 23
        let caps: UInt64 = 1 << 16
        XCTAssertEqual(state.passthroughFlags(keyCode: 79, isFlagsChanged: false, flags: function), 0)
        XCTAssertEqual(state.passthroughFlags(keyCode: 0, isFlagsChanged: false, flags: caps), caps)
        XCTAssertEqual(state.passthroughFlags(keyCode: 63, isFlagsChanged: true, flags: function), function)
        XCTAssertEqual(state.passthroughFlags(keyCode: 79, isFlagsChanged: false, flags: function), function)
        XCTAssertEqual(state.passthroughFlags(keyCode: 0, isFlagsChanged: false, flags: function), function)
        XCTAssertEqual(state.passthroughFlags(keyCode: 63, isFlagsChanged: true, flags: 0), 0)
        XCTAssertEqual(state.passthroughFlags(keyCode: 79, isFlagsChanged: false, flags: function), 0)
    }

    func testNativeControlReleaseStaysNativeAfterReloadMapsIt() {
        var state = SessionPhysicalModifierState()
        let control: UInt32 = 224
        let controlFlags = SessionKeyMap.modifierFlags(for: control)
        let controlSide = SessionKeyMap.deviceModifierFlag(for: control)

        XCTAssertEqual(state.updateKeyboardModifiers(flags: controlFlags, engineInputs: []) { _ in false }.flags, controlFlags)
        XCTAssertEqual(state.updateKeyboardModifiers(flags: controlFlags, engineInputs: []) { _ in true }.flags, controlFlags)

        let release = state.updateKeyboardModifiers(flags: 0, engineInputs: []) { _ in true }
        XCTAssertEqual(release.flags, 0)
        XCTAssertEqual(release.nativeEventSides, controlSide)

        let nextPress = state.updateKeyboardModifiers(flags: controlFlags, engineInputs: []) { _ in true }
        XCTAssertEqual(nextPress.flags, 0)
        XCTAssertEqual(nextPress.nativeEventSides, 0)
    }

    func testUnmappingHeldEngineControlDoesNotMakeItNative() {
        var state = SessionPhysicalModifierState()
        let control: UInt32 = 224
        let flags = SessionKeyMap.modifierFlags(for: control)

        let afterReload = state.updateKeyboardModifiers(flags: flags, engineInputs: [control]) { _ in false }
        XCTAssertEqual(afterReload.flags, 0)
        XCTAssertEqual(afterReload.nativeEventSides, 0)
    }

    private func event(_ usage: UInt32, _ value: UInt64, page: UInt32 = 7) -> KanataHostBridgePassthruOutputEvent {
        .init(value: value, usagePage: page, usage: usage)
    }

    func testPhysicalMapIncludesANSIISOJISKeypadAndAllModifierSides() {
        XCTAssertEqual(SessionKeyMap.keyCodeToUsage[12], 20)
        XCTAssertEqual(SessionKeyMap.keyCodeToUsage[10], 100)
        XCTAssertEqual(SessionKeyMap.keyCodeToUsage[93], 137)
        XCTAssertEqual(SessionKeyMap.keyCodeToUsage[76], 88)
        XCTAssertEqual(SessionKeyMap.keyCodeToUsage[90], 111)
        for usage: UInt32 in 224 ... 231 {
            XCTAssertNotNil(SessionKeyMap.keyCode(forUsage: usage))
            XCTAssertNotEqual(SessionKeyMap.deviceModifierFlag(for: usage), 0)
        }
        XCTAssertNil(SessionKeyMap.keyCodeToUsage[63]) // Fn is not a USB keyboard key.
        XCTAssertEqual(Set(SessionKeyMap.keyCodeToUsage.values).count, SessionKeyMap.keyCodeToUsage.count)
    }

    func testControlHoldThenLetterAndReleaseMatchesHomeRowModifierChord() throws {
        var state = SessionOutputState()
        let control = try state.translate(event(224, 1))
        XCTAssertEqual(control.keyCode, 59)
        XCTAssertEqual(control.flags, SessionKeyMap.modifierFlags(for: 224))
        let letter = try state.translate(event(4, 1))
        XCTAssertEqual(letter.keyCode, 0)
        XCTAssertEqual(letter.flags, control.flags)
        XCTAssertEqual(try state.translate(event(4, 0)).flags, control.flags)
        XCTAssertEqual(try state.translate(event(224, 0)).flags, 0)
        XCTAssertTrue(state.heldUsages.isEmpty)
    }

    func testOneSideReleasePreservesOtherSideModifier() throws {
        var state = SessionOutputState()
        _ = try state.translate(event(225, 1))
        _ = try state.translate(event(229, 1))
        let release = try state.translate(event(225, 0))
        XCTAssertEqual(release.flags, SessionKeyMap.modifierFlags(for: 229))
        XCTAssertEqual(state.releaseAll().last?.flags, 0)
    }

    func testRepeatsKeepPressLedgerAndCleanupReleasesOrdinaryKeysFirst() throws {
        var state = SessionOutputState()
        _ = try state.translate(event(224, 1))
        _ = try state.translate(event(4, 1))
        XCTAssertTrue(try state.translate(event(4, 2)).isRepeat)
        let releases = state.releaseAll()
        XCTAssertEqual(releases.map(\.keyCode), [0, 59])
        XCTAssertTrue(releases.allSatisfy { !$0.isDown && !$0.isRepeat })
        XCTAssertNotEqual(releases.first?.flags, 0)
        XCTAssertEqual(releases.last?.flags, 0)
        XCTAssertTrue(state.releaseAll().isEmpty)
    }

    func testUnknownOutputFailsWithoutChangingHeldLedger() throws {
        var state = SessionOutputState()
        _ = try state.translate(event(224, 1))
        for unsupported in [event(4, 3), event(0xFFFF, 1), event(4, 1, page: 12)] {
            XCTAssertThrowsError(try state.translate(unsupported))
            XCTAssertEqual(state.heldUsages, [224])
        }
        XCTAssertThrowsError(try state.translate(event(4, 2)))
        XCTAssertEqual(state.releaseAll().count, 1)
    }

    func testCapsOutputCannotEnterOrDisturbOwnedReleaseLedger() throws {
        var state = SessionOutputState()
        _ = try state.translate(event(224, 1))
        _ = try state.translate(event(4, 1))
        for value: UInt64 in [1, 2, 0] {
            XCTAssertThrowsError(try state.translate(event(57, value))) { error in
                XCTAssertEqual(error as? SessionOutputState.Failure,
                               .unsupportedEvent(page: 7, usage: 57, value: value))
            }
            XCTAssertEqual(state.heldUsages, [224, 4])
        }
        XCTAssertEqual(state.releaseAll().map(\.keyCode), [0, 59])
        XCTAssertTrue(state.heldUsages.isEmpty)
    }

    func testReportRejectsStaleForeignAndFutureEvidence() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let report = SessionRuntimeReport(
            nonce: "owned", pid: 100, uid: 501, state: .running,
            accessibility: true, effectiveInputAccess: true, tapActive: true,
            inputCount: 2, outputCount: 2, timestamp: now
        )
        XCTAssertTrue(report.isCurrent(nonce: "owned", pid: 100, uid: 501, now: now))
        XCTAssertFalse(report.isCurrent(nonce: "foreign", pid: 100, uid: 501, now: now))
        XCTAssertFalse(report.isCurrent(nonce: "owned", pid: 101, uid: 501, now: now))
        XCTAssertFalse(report.isCurrent(nonce: "owned", pid: 100, uid: 0, now: now))
        XCTAssertFalse(report.isCurrent(nonce: "owned", pid: 100, uid: 501, now: now.addingTimeInterval(3)))
        XCTAssertFalse(report.isCurrent(nonce: "owned", pid: 100, uid: 501, now: now.addingTimeInterval(-2)))
        XCTAssertEqual(try JSONDecoder().decode(SessionRuntimeReport.self, from: JSONEncoder().encode(report)), report)
    }

    func testStaleCrashLedgerRetainsOwnedOutputWithoutClaimingReadiness() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let report = SessionRuntimeReport(
            nonce: "owned", pid: 100, uid: 501, state: .running,
            accessibility: true, effectiveInputAccess: true, tapActive: true,
            inputCount: 1, outputCount: 1,
            timestamp: now.addingTimeInterval(-60), heldOutputUsages: [4, 224]
        )
        XCTAssertFalse(report.isCurrent(nonce: "owned", pid: 100, uid: 501, now: now))
        XCTAssertTrue(report.belongsTo(nonce: "owned", pid: 100, uid: 501))
        XCTAssertFalse(report.belongsTo(nonce: "foreign", pid: 100, uid: 501))
        XCTAssertFalse(report.belongsTo(nonce: "owned", pid: 101, uid: 501))
        XCTAssertFalse(report.belongsTo(nonce: "owned", pid: 100, uid: 0))
        var outputs = SessionOutputState()
        for usage in report.heldOutputUsages {
            _ = try outputs.translate(event(usage, 1))
        }
        let releases = outputs.releaseAll()
        XCTAssertEqual(releases.map(\.keyCode), [0, 59])
        XCTAssertTrue(releases.allSatisfy { !$0.isDown })
        XCTAssertTrue(outputs.heldUsages.isEmpty)
    }

    // MARK: - Media keys (phase 6)

    private func media(_ usage: UInt32, _ value: UInt64) -> KanataHostBridgePassthruOutputEvent {
        .init(value: value, usagePage: SessionKeyMap.consumerPage, usage: usage)
    }

    func testMediaKeysTranslateToSystemDefinedKeyTypesAndDropRepeats() throws {
        var state = SessionOutputState()
        let down = try XCTUnwrap(try state.translateMedia(media(0xE9, 1)))
        XCTAssertEqual(down, SessionMediaOutput(usage: 0xE9, keyType: 0, isDown: true))
        XCTAssertEqual(state.heldMediaUsages, [0xE9])
        // macOS repeats a held media key itself; Kanata's repeat is dropped, not posted.
        XCTAssertNil(try state.translateMedia(media(0xE9, 2)))
        XCTAssertThrowsError(try state.translateMedia(media(0xEA, 2)))
        let up = try XCTUnwrap(try state.translateMedia(media(0xE9, 0)))
        XCTAssertFalse(up.isDown)
        XCTAssertTrue(state.heldMediaUsages.isEmpty)
        XCTAssertEqual(try state.translateMedia(media(0xCD, 1))?.keyType, 16) // play/pause
        XCTAssertEqual(try state.translateMedia(media(0x6F, 1))?.keyType, 2) // brightness up
    }

    func testUnknownConsumerUsageAndKeyboardPageAreRefusedByTheMediaLedger() {
        var state = SessionOutputState()
        XCTAssertThrowsError(try state.translateMedia(media(0xB7, 1))) // stop: not posted
        XCTAssertThrowsError(try state.translateMedia(.init(value: 1, usagePage: 7, usage: 4)))
        XCTAssertThrowsError(try state.translate(media(0xE9, 1)), "the key ledger never takes a media key")
        XCTAssertTrue(state.heldMediaUsages.isEmpty)
    }

    @MainActor
    func testCleanupReleasesHeldMediaKeysAndKeysIndependently() throws {
        var state = SessionOutputState()
        _ = try state.translate(.init(value: 1, usagePage: 7, usage: 4))
        _ = try state.translateMedia(media(0xE9, 1))
        _ = try state.translateMedia(media(0xCD, 1))
        var keys: [UInt16] = [], mediaUp: [UInt32] = []
        SessionRuntimeWorker.releaseOwnedOutputs(&state, post: { keys.append($0.keyCode); return true },
                                                 postMedia: { mediaUp.append($0.usage); return !$0.isDown && $0.usage != 0xCD })
        XCTAssertEqual(keys, [0])
        XCTAssertEqual(mediaUp, [0xCD, 0xE9])
        // A release that could not be posted stays in the ledger for the next attempt.
        XCTAssertEqual(state.heldMediaUsages, [0xCD])
        XCTAssertTrue(state.heldUsages.isEmpty)
    }

    func testSystemDefinedEventCarriesKeyTypeAndDirection() throws {
        let down = try XCTUnwrap(SessionRuntimeWorker.mediaEvent(keyType: 0, isDown: true))
        XCTAssertEqual(down.subtype.rawValue, 8)
        XCTAssertEqual((down.data1 >> 16) & 0xFFFF, 0)
        XCTAssertEqual((down.data1 >> 8) & 0xFF, 0xA)
        let up = try XCTUnwrap(SessionRuntimeWorker.mediaEvent(keyType: 17, isDown: false))
        XCTAssertEqual((up.data1 >> 16) & 0xFFFF, 17)
        XCTAssertEqual((up.data1 >> 8) & 0xFF, 0xB)
    }

    // MARK: - Media keys as inputs (phase 6, part 2)

    func testSystemDefinedMediaEventsDecodeToConsumerInputs() {
        func data1(_ keyType: Int, _ state: Int, isRepeat: Bool = false) -> Int {
            (keyType << 16) | (state << 8) | (isRepeat ? 1 : 0)
        }
        XCTAssertEqual(SessionKeyMap.mediaInput(subtype: 8, data1: data1(7, 0xA))?.usage, 0xE2)
        XCTAssertEqual(SessionKeyMap.mediaInput(subtype: 8, data1: data1(7, 0xA))?.value, 1)
        XCTAssertEqual(SessionKeyMap.mediaInput(subtype: 8, data1: data1(7, 0xA, isRepeat: true))?.value, 2)
        XCTAssertEqual(SessionKeyMap.mediaInput(subtype: 8, data1: data1(7, 0xB))?.value, 0)
        XCTAssertEqual(SessionKeyMap.mediaInput(subtype: 8, data1: data1(0, 0xA))?.usage, 0xE9) // volume up
        XCTAssertEqual(SessionKeyMap.mediaInput(subtype: 8, data1: data1(3, 0xA))?.usage, 0x70) // brightness down
        XCTAssertNil(SessionKeyMap.mediaInput(subtype: 8, data1: data1(21, 0xA)), "keyboard backlight is not in the table")
        XCTAssertNil(SessionKeyMap.mediaInput(subtype: 7, data1: data1(7, 0xA)), "only subtype 8 carries media keys")
        XCTAssertNil(SessionKeyMap.mediaInput(subtype: 8, data1: data1(7, 0x5)))
    }

    /// Every media input round-trips to the NX type the output path posts.
    func testMediaInputAndOutputTablesAgree() {
        for (usage, keyType) in SessionKeyMap.consumerUsageToMediaKeyType {
            XCTAssertEqual(SessionKeyMap.mediaInput(subtype: 8, data1: (keyType << 16) | (0xA << 8))?.usage, usage)
        }
    }

    func testNativeIdentityModifierPassesOnlyWhenTheEngineCannotReorderIt() {
        let shift: UInt32 = 225
        var native = SessionNativeIdentityModifiers()

        // Busy engine, or another engine key already emits Shift: engine route.
        XCTAssertFalse(native.passNatively(usage: shift, isDown: true, owners: 0, engineSettled: false, engineHolds: false))
        XCTAssertFalse(native.passNatively(usage: shift, isDown: true, owners: 1, engineSettled: true, engineHolds: true))
        XCTAssertFalse(native.passNatively(usage: shift, isDown: false, owners: 1, engineSettled: true, engineHolds: true))

        // Idle: the hardware press passes and the engine's replay is dropped once.
        XCTAssertTrue(native.passNatively(usage: shift, isDown: true, owners: 0, engineSettled: true, engineHolds: false))
        XCTAssertFalse(native.dropsReplay(usage: shift, isDown: false))
        XCTAssertTrue(native.dropsReplay(usage: shift, isDown: true))
        XCTAssertFalse(native.dropsReplay(usage: shift, isDown: true))

        // A key in flight at release: the engine orders the release after it.
        XCTAssertFalse(native.passNatively(usage: shift, isDown: false, owners: 1, engineSettled: false, engineHolds: true))
        XCTAssertFalse(native.expectsReplays)

        // Idle release passes; its replay is dropped.
        XCTAssertTrue(native.passNatively(usage: shift, isDown: true, owners: 0, engineSettled: true, engineHolds: false))
        XCTAssertTrue(native.dropsReplay(usage: shift, isDown: true))
        XCTAssertTrue(native.passNatively(usage: shift, isDown: false, owners: 1, engineSettled: true, engineHolds: true))
        XCTAssertTrue(native.dropsReplay(usage: shift, isDown: false))

        // A tap released before the press replay arrives passes both ways and
        // drops both replays, so the hardware release is never swallowed.
        XCTAssertTrue(native.passNatively(usage: shift, isDown: true, owners: 0, engineSettled: true, engineHolds: false))
        XCTAssertTrue(native.passNatively(usage: shift, isDown: false, owners: 0, engineSettled: false, engineHolds: false))
        XCTAssertTrue(native.dropsReplay(usage: shift, isDown: true))
        XCTAssertTrue(native.dropsReplay(usage: shift, isDown: false))
        XCTAssertFalse(native.expectsReplays)
    }

    func testModifiersPressedOrReleasedTogetherAreReportedTogether() {
        let option: UInt32 = 226
        let command: UInt32 = 227
        var native = SessionNativeIdentityModifiers()
        for usage in [option, command] {
            XCTAssertTrue(native.passNatively(usage: usage, isDown: true, owners: 0, engineSettled: true, engineHolds: false))
        }
        XCTAssertEqual(native.systemHolds([]), [option, command], "Neither replay has arrived")
        for usage in [option, command] {
            XCTAssertTrue(native.dropsReplay(usage: usage, isDown: true))
        }
        XCTAssertTrue(native.passNatively(usage: option, isDown: false, owners: 1, engineSettled: true, engineHolds: true))
        XCTAssertEqual(native.systemHolds([option, command]), [command])
        XCTAssertTrue(native.passNatively(usage: command, isDown: false, owners: 1, engineSettled: true, engineHolds: true))
        XCTAssertEqual(native.systemHolds([option, command]), [], "Option stayed held until the next key press")
    }

    func testOwedReplaysAreStaleOnlyOnceTheEngineShowsThemProcessedOrNotIdentity() {
        typealias Native = SessionNativeIdentityModifiers
        XCTAssertFalse(Native.replaysAreStale(owed: [true], owners: 0), "press may still be in the channel")
        XCTAssertTrue(Native.replaysAreStale(owed: [true], owners: 1))
        XCTAssertFalse(Native.replaysAreStale(owed: [false], owners: 1))
        XCTAssertTrue(Native.replaysAreStale(owed: [false], owners: 0))
        XCTAssertFalse(Native.replaysAreStale(owed: [true, false], owners: 0))
        XCTAssertTrue(Native.replaysAreStale(owed: [true, false], owners: -1), "a reload made it a hold")
    }
}
